//! Copiar e mover arquivos entre o computador e o celular MTP, e dentro do celular, via libmtp.
//! Mesma linguagem de eventos do `--transfer` (`start`, `progress`, `done`, `error`, um JSON por linha),
//! então o cartão de progresso do Kappa serve sem mudança.
//!
//! Regras de segurança e estabilidade:
//! - Caminhos no celular chegam como NOMES a partir da raiz do storage (ids do Android mudam a cada sessão)
//!   e são resolvidos dentro da mesma sessão. Nomes vindos do aparelho nunca viram caminho sem limpeza.
//! - Um processo por vez fala com o aparelho (trava de sessão); a cópia inteira usa uma sessão só.
//! - SIGTERM cancela de forma limpa: o callback da libmtp devolve "cancelar", o parcial é removido.
//! - "Mover" só apaga a origem depois de conferir o tamanho do que foi copiado.

use std::collections::HashSet;
use std::ffi::{CString, c_int, c_void};
use std::os::unix::fs::OpenOptionsExt;
use std::os::unix::io::AsRawFd;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

use serde_json::json;

use super::file_ops::{FileOperations, contains_mount, require_absolute};
use super::mtp::{
    FILETYPE_UNKNOWN, FOLDER_ROOT, ItemRow, LIBMTP_Copy_Object, LIBMTP_Create_Folder, LIBMTP_Delete_Object,
    LIBMTP_Get_File_To_File_Descriptor, LIBMTP_Get_Filemetadata, LIBMTP_Set_File_Name, LIBMTP_Move_Object, LIBMTP_Send_File_From_File_Descriptor,
    LIBMTP_new_file_t, MAX_DEPTH, MtpDevice, StdoutToStderr, descend, init_once, lock_session, parse_device_id,
    read_items, valid_folder_name, with_device,
};

/// Teto de itens por operação (pastas gigantes são recusadas antes de começar)
const MAX_ENTRIES: usize = 200_000;
const EMIT_EVERY: Duration = Duration::from_millis(100);
/// Quanto esperar pelo aparelho se outra operação o estiver usando
const LOCK_WAIT: Duration = Duration::from_secs(20);

/// stdout original (o fd 1 fica apontando para o stderr enquanto a libmtp trabalha, para o ruído dela não quebrar o JSON)
static OUT_FD: std::sync::atomic::AtomicI32 = std::sync::atomic::AtomicI32::new(1);

fn emit(value: serde_json::Value) {
    let line = format!("{}\n", value);
    let bytes = line.as_bytes();
    let fd = OUT_FD.load(Ordering::Relaxed);
    let mut off = 0usize;
    while off < bytes.len() {
        // SAFETY: escreve num buffer válido para o descritor guardado; EINTR é repetido
        let n = unsafe { libc::write(fd, bytes[off..].as_ptr().cast(), bytes.len() - off) };
        if n < 0 {
            if std::io::Error::last_os_error().kind() == std::io::ErrorKind::Interrupted {
                continue;
            }
            return;
        }
        off += n as usize;
    }
}

/// Marcado pelo handler de SIGTERM/SIGINT; o callback de progresso e os laços consultam.
static CANCEL: AtomicBool = AtomicBool::new(false);

extern "C" fn on_signal(_: c_int) {
    CANCEL.store(true, Ordering::Relaxed);
}

fn install_cancel_handler() {
    // SAFETY: o handler só faz um store atômico (seguro em contexto de sinal)
    unsafe {
        libc::signal(libc::SIGTERM, on_signal as *const () as usize);
        libc::signal(libc::SIGINT, on_signal as *const () as usize);
    }
}

fn cancelled() -> bool {
    CANCEL.load(Ordering::Relaxed)
}

fn kind_text(kind: &str) -> String {
    match kind {
        "device_not_found" => "Celular não encontrado. Desbloqueie e escolha Transferência de arquivos (MTP).".into(),
        "device_busy" => "Aparelho ocupado ou sem permissão de acesso USB.".into(),
        "storage_unavailable" => "Nenhum armazenamento disponível. Desbloqueie o celular e escolha Transferência de arquivos (MTP).".into(),
        "path_not_found" => "Pasta ou arquivo não encontrado no aparelho.".into(),
        "list_failed" => "O aparelho recusou listar uma pasta. Tente de novo.".into(),
        other => format!("Erro no aparelho ({other})."),
    }
}

// ── Utilitários puros (testáveis sem aparelho) ──────────────────────────────

/// Caminho relativo à raiz do storage, separado por `/`: segmentos válidos, sem `.` nem `..`
pub fn split_rel(rel: &str) -> Option<Vec<&str>> {
    let segs: Vec<&str> = rel.split('/').filter(|s| !s.is_empty()).collect();
    if segs.is_empty() || segs.len() > MAX_DEPTH || !segs.iter().all(|s| valid_folder_name(s) && *s != "." && *s != "..") {
        return None;
    }
    Some(segs)
}

/// Como `split_rel`, mas aceita vazio (= raiz do storage)
pub fn split_dir(rel: &str) -> Option<Vec<&str>> {
    let segs: Vec<&str> = rel.split('/').filter(|s| !s.is_empty()).collect();
    if segs.len() > MAX_DEPTH || !segs.iter().all(|s| valid_folder_name(s) && *s != "." && *s != "..") {
        return None;
    }
    Some(segs)
}

/// Nome vindo do aparelho transformado em nome local seguro; `None` = pular o item
pub fn local_name(name: &str) -> Option<String> {
    let cleaned: String = name.chars().map(|c| if c == '/' || c == '\0' || c.is_control() { '_' } else { c }).collect();
    let cleaned = cleaned.trim().to_string();
    if cleaned.is_empty() || cleaned == "." || cleaned == ".." || cleaned.len() > 255 {
        return None;
    }
    Some(cleaned)
}

/// Escolhe `nome (1).ext`, `nome (2).ext`… quando o nome já existe na pasta do celular
pub fn unique_remote_name(existing_lower: &HashSet<String>, name: &str, is_dir: bool) -> String {
    if !existing_lower.contains(&name.to_lowercase()) {
        return name.to_string();
    }
    let (stem, ext) = if is_dir {
        (name.to_string(), String::new())
    } else {
        match name.rfind('.') {
            Some(i) if i > 0 => (name[..i].to_string(), name[i..].to_string()),
            _ => (name.to_string(), String::new()),
        }
    };
    let mut n = 1u32;
    loop {
        let candidate = format!("{stem} ({n}){ext}");
        if !existing_lower.contains(&candidate.to_lowercase()) {
            return candidate;
        }
        n += 1;
    }
}

// ── Estado e progresso ──────────────────────────────────────────────────────

struct Xfer {
    total: u64,
    done: u64,
    items: usize,
    index: usize,
    name: String,
    dest: String,
    skipped: u64,
    kept: u64,
    started: Instant,
    last_emit: Instant,
}

impl Xfer {
    fn new(total: u64, items: usize) -> Self {
        let now = Instant::now();
        Xfer { total, done: 0, items, index: 0, name: String::new(), dest: String::new(), skipped: 0, kept: 0, started: now, last_emit: now - EMIT_EVERY }
    }

    fn progress(&mut self, force: bool) {
        if !force && self.last_emit.elapsed() < EMIT_EVERY {
            return;
        }
        self.last_emit = Instant::now();
        let secs = self.started.elapsed().as_secs_f64().max(0.001);
        emit(json!({
            "event": "progress",
            "done": self.done,
            "total": self.total,
            "index": self.index,
            "items": self.items,
            "name": self.name,
            "dest": self.dest,
            "speed": (self.done as f64 / secs) as u64,
        }));
    }
}

/// Contexto passado à libmtp no callback: ponteiro para o estado e quanto já tinha sido feito antes do arquivo
struct CbCtx {
    xfer: *mut Xfer,
    base: u64,
}

unsafe extern "C" fn progress_cb(sent: u64, _total: u64, data: *const c_void) -> c_int {
    if cancelled() {
        return 1;
    }
    // SAFETY: `data` aponta para um CbCtx vivo durante a chamada da libmtp; `xfer` idem
    let ctx = unsafe { &*(data as *const CbCtx) };
    let x = unsafe { &mut *ctx.xfer };
    // A libmtp conta cabeçalhos do protocolo no "enviado": nunca passa do total
    x.done = (ctx.base + sent).min(x.total);
    x.progress(false);
    0
}

fn io_err(msg: impl Into<String>) -> String {
    msg.into()
}

// ── Baixar: celular → computador ────────────────────────────────────────────

enum RNode {
    File { id: u32, name: String, size: u64 },
    Dir { id: u32, name: String, children: Vec<RNode> },
}

impl RNode {
    fn name(&self) -> &str {
        match self {
            RNode::File { name, .. } | RNode::Dir { name, .. } => name,
        }
    }
    fn is_dir(&self) -> bool {
        matches!(self, RNode::Dir { .. })
    }
    fn size(&self) -> u64 {
        match self {
            RNode::File { size, .. } => *size,
            RNode::Dir { children, .. } => children.iter().map(RNode::size).sum(),
        }
    }
}

/// Acha o item pelo caminho de nomes, listando cada nível na sessão atual
fn resolve(dev: *mut MtpDevice, storage: u32, segs: &[&str]) -> Result<ItemRow, String> {
    let mut parent = FOLDER_ROOT;
    for seg in &segs[..segs.len() - 1] {
        let items = read_items(dev, storage, parent).map_err(kind_text)?;
        match items.iter().find(|(_, n, dir, _, _)| *dir && n == seg) {
            Some((id, ..)) => parent = *id,
            None => return Err(kind_text("path_not_found")),
        }
    }
    let items = read_items(dev, storage, parent).map_err(kind_text)?;
    let last = segs[segs.len() - 1];
    items.into_iter().find(|(_, n, ..)| n == last).ok_or_else(|| kind_text("path_not_found"))
}

fn build_remote(dev: *mut MtpDevice, storage: u32, row: &ItemRow, depth: usize, count: &mut usize) -> Result<RNode, String> {
    if cancelled() {
        return Err(io_err("Operação cancelada"));
    }
    *count += 1;
    if *count > MAX_ENTRIES || depth > MAX_DEPTH {
        return Err(io_err("Pasta grande ou profunda demais para uma única operação"));
    }
    let (id, name, is_dir, size, _) = row;
    if !*is_dir {
        return Ok(RNode::File { id: *id, name: name.clone(), size: *size });
    }
    let kids = read_items(dev, storage, *id).map_err(kind_text)?;
    let mut children = Vec::with_capacity(kids.len());
    for k in &kids {
        children.push(build_remote(dev, storage, k, depth + 1, count)?);
    }
    Ok(RNode::Dir { id: *id, name: name.clone(), children })
}

fn download_file(xfer: &mut Xfer, dev: *mut MtpDevice, id: u32, size: u64, target: &Path, delete_after: bool) -> Result<(), String> {
    let file = std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o644)
        .custom_flags(libc::O_NOFOLLOW)
        .open(target)
        .map_err(|e| io_err(format!("Não foi possível criar {}: {e}", target.display())))?;
    let base = xfer.done;
    let ctx = CbCtx { xfer: xfer as *mut Xfer, base };
    // SAFETY: `file` e `ctx` vivem durante a chamada; o callback só lê `ctx` e atualiza `xfer`
    let rc = unsafe { LIBMTP_Get_File_To_File_Descriptor(dev, id, file.as_raw_fd(), Some(progress_cb), &ctx as *const CbCtx as *const c_void) };
    if cancelled() {
        return Err(io_err("Operação cancelada"));
    }
    if rc != 0 {
        return Err(io_err("O aparelho interrompeu a transferência. Confira o cabo e tente de novo."));
    }
    file.sync_all().map_err(|e| io_err(format!("Erro ao gravar: {e}")))?;
    let got = file.metadata().map(|m| m.len()).unwrap_or(0);
    if got != size {
        return Err(io_err("O arquivo chegou incompleto; a origem foi mantida"));
    }
    xfer.done = base + size;
    xfer.progress(false);
    if delete_after {
        // SAFETY: `dev` válido na sessão; só apaga depois de o tamanho conferir
        if unsafe { LIBMTP_Delete_Object(dev, id) } != 0 {
            xfer.kept += 1;
        }
    }
    Ok(())
}

fn download_node(xfer: &mut Xfer, dev: *mut MtpDevice, node: &RNode, target: &Path, delete_after: bool) -> Result<bool, String> {
    if cancelled() {
        return Err(io_err("Operação cancelada"));
    }
    match node {
        RNode::File { id, size, .. } => {
            download_file(xfer, dev, *id, *size, target, delete_after)?;
            Ok(true)
        }
        RNode::Dir { id, children, .. } => {
            std::os::unix::fs::DirBuilderExt::mode(&mut std::fs::DirBuilder::new(), 0o755)
                .create(target)
                .map_err(|e| io_err(format!("Não foi possível criar a pasta {}: {e}", target.display())))?;
            let mut all_ok = true;
            for child in children {
                let Some(name) = local_name(child.name()) else {
                    xfer.skipped += 1;
                    all_ok = false;
                    continue;
                };
                let child_target = FileOperations::find_unique_target_path(target, std::ffi::OsStr::new(&name), child.is_dir());
                let ok = download_node(xfer, dev, child, &child_target, delete_after)?;
                all_ok &= ok;
            }
            if delete_after && all_ok {
                // SAFETY: pasta já esvaziada (cada arquivo foi apagado depois de conferido)
                if unsafe { LIBMTP_Delete_Object(dev, *id) } != 0 {
                    xfer.kept += 1;
                }
            }
            Ok(all_ok)
        }
    }
}

fn remove_partial(path: &Path) {
    match std::fs::symlink_metadata(path) {
        Ok(m) if m.is_dir() => {
            let _ = std::fs::remove_dir_all(path);
        }
        Ok(_) => {
            let _ = std::fs::remove_file(path);
        }
        Err(_) => {}
    }
}

/// Espaço que sempre deve sobrar no disco local
const DISK_RESERVE: u64 = 256 * 1024 * 1024;

fn free_space(path: &Path) -> u64 {
    use std::os::unix::ffi::OsStrExt;
    let Ok(c) = CString::new(path.as_os_str().as_bytes()) else { return 0 };
    // SAFETY: statvfs preenche a estrutura local; `c` é uma string C válida
    unsafe {
        let mut st: libc::statvfs = std::mem::zeroed();
        if libc::statvfs(c.as_ptr(), &mut st) != 0 {
            return 0;
        }
        (st.f_bavail as u64).saturating_mul(st.f_frsize as u64)
    }
}

/// Cria a pasta de destino. Dentro de `$XDG_RUNTIME_DIR/kappa` (cache de "abrir") tudo nasce `0700`,
/// para outro usuário da máquina nunca ler uma cópia temporária; fora dela segue o umask normal.
fn ensure_dest_dir(dest: &Path) -> Result<(), String> {
    use std::os::unix::fs::DirBuilderExt;
    let private = dirs::runtime_dir().map(|b| dest.starts_with(b.join("kappa"))).unwrap_or(false);
    let mut b = std::fs::DirBuilder::new();
    b.recursive(true);
    if private {
        b.mode(0o700);
    }
    b.create(dest).map_err(|e| format!("Não foi possível criar a pasta de destino: {e}"))
}

/// `--mtp-pull <dev> <storage> <pasta_local> <copy|move> <caminho_no_celular>...`
pub fn pull(device: &str, storage: &str, dest_dir: &str, mode: &str, rels: &[&str]) -> Result<(), String> {
    let id = parse_device_id(device).ok_or_else(|| io_err("Aparelho inválido"))?;
    let storage: u32 = storage.parse().map_err(|_| io_err("Armazenamento inválido"))?;
    require_absolute(dest_dir).map_err(|e| e.to_string())?;
    let delete_after = mode == "move";
    let mut segs_list = Vec::new();
    for rel in rels {
        segs_list.push(split_rel(rel).ok_or_else(|| io_err("Caminho inválido no celular"))?);
    }
    if segs_list.is_empty() {
        return Err(io_err("Nada para copiar"));
    }
    let dest = PathBuf::from(dest_dir);
    ensure_dest_dir(&dest)?;

    let _redirect = StdoutToStderr::new();
    if let Some(r) = &_redirect {
        OUT_FD.store(r.original_fd(), Ordering::Relaxed);
    }
    init_once();
    install_cancel_handler();
    let _lock = lock_session(LOCK_WAIT).ok_or_else(|| io_err("O aparelho está ocupado em outra operação. Tente de novo."))?;

    with_device(id, |dev| -> Result<(), String> {
        let mut nodes = Vec::new();
        let mut count = 0usize;
        for segs in &segs_list {
            let row = resolve(dev, storage, segs)?;
            nodes.push(build_remote(dev, storage, &row, 0, &mut count)?);
        }
        let total: u64 = nodes.iter().map(RNode::size).sum();
        // Tamanho declarado pelo aparelho: não deixa encher o disco (sempre sobra uma reserva)
        if total.saturating_add(DISK_RESERVE) > free_space(&dest) {
            return Err(io_err("Espaço em disco insuficiente para esta cópia"));
        }
        let mut xfer = Xfer::new(total, nodes.len());
        emit(json!({ "event": "start", "mode": if delete_after { "move" } else { "copy" }, "total": total, "items": nodes.len(), "dest": dest }));

        let mut results: Vec<PathBuf> = Vec::new();
        for (i, node) in nodes.iter().enumerate() {
            xfer.index = i;
            let Some(name) = local_name(node.name()) else {
                xfer.skipped += 1;
                continue;
            };
            let target = FileOperations::find_unique_target_path(&dest, std::ffi::OsStr::new(&name), node.is_dir());
            xfer.name = name;
            xfer.dest = target.to_string_lossy().to_string();
            xfer.progress(true);
            if let Err(e) = download_node(&mut xfer, dev, node, &target, delete_after) {
                // Nunca deixa cópia pela metade; a origem no celular continua intacta
                remove_partial(&target);
                return Err(e);
            }
            results.push(target);
        }
        xfer.dest = String::new();
        xfer.progress(true);
        emit(json!({
            "event": "done",
            "paths": results,
            "bytes": xfer.done,
            "seconds": xfer.started.elapsed().as_secs_f64(),
            "skipped": xfer.skipped,
            "kept": xfer.kept,
        }));
        Ok(())
    })
    .map_err(kind_text)?
}

// ── Enviar: computador → celular ────────────────────────────────────────────

enum LNode {
    File { path: PathBuf, name: String, size: u64, mtime: i64 },
    Dir { path: PathBuf, name: String, children: Vec<LNode> },
}

impl LNode {
    fn name(&self) -> &str {
        match self {
            LNode::File { name, .. } | LNode::Dir { name, .. } => name,
        }
    }
    fn is_dir(&self) -> bool {
        matches!(self, LNode::Dir { .. })
    }
    fn size(&self) -> u64 {
        match self {
            LNode::File { size, .. } => *size,
            LNode::Dir { children, .. } => children.iter().map(LNode::size).sum(),
        }
    }
}

/// Lê a árvore local sem seguir links; links, pipes e dispositivos são pulados (e contados)
fn build_local(path: &Path, depth: usize, count: &mut usize, skipped: &mut u64) -> Result<Option<LNode>, String> {
    *count += 1;
    if *count > MAX_ENTRIES || depth > MAX_DEPTH {
        return Err(io_err("Pasta grande ou profunda demais para uma única operação"));
    }
    let meta = std::fs::symlink_metadata(path).map_err(|e| io_err(format!("{}: {e}", path.display())))?;
    // Nomes com controle ou muito longos não são enviados: o aparelho os trataria de forma imprevisível
    let name = path.file_name().map(|n| n.to_string_lossy().to_string()).unwrap_or_default();
    let name = if valid_folder_name(&name) { name } else { String::new() };
    if name.is_empty() {
        *skipped += 1;
        return Ok(None);
    }
    if meta.is_file() {
        let mtime = std::os::unix::fs::MetadataExt::mtime(&meta);
        return Ok(Some(LNode::File { path: path.to_path_buf(), name, size: meta.len(), mtime }));
    }
    if meta.is_dir() {
        let mut children = Vec::new();
        let mut entries: Vec<_> = std::fs::read_dir(path).map_err(|e| io_err(format!("{}: {e}", path.display())))?.filter_map(|e| e.ok()).collect();
        entries.sort_by_key(|e| e.file_name());
        for entry in entries {
            match build_local(&entry.path(), depth + 1, count, skipped)? {
                Some(n) => children.push(n),
                None => {} // já contado por build_local
            }
        }
        return Ok(Some(LNode::Dir { path: path.to_path_buf(), name, children }));
    }
    // link simbólico, pipe, socket ou dispositivo
    *skipped += 1;
    Ok(None)
}

fn create_remote_folder(dev: *mut MtpDevice, storage: u32, parent: u32, name: &str) -> Result<u32, String> {
    // O aparelho pode ajustar o nome no lugar (caracteres inválidos), então o buffer é mutável
    let mut buf: Vec<u8> = name.as_bytes().to_vec();
    if buf.contains(&0) {
        return Err(io_err("Nome inválido"));
    }
    buf.push(0);
    // SAFETY: `buf` é uma string C válida e mutável durante a chamada
    let id = unsafe { LIBMTP_Create_Folder(dev, buf.as_mut_ptr() as *mut std::ffi::c_char, parent, storage) };
    if id == 0 {
        return Err(io_err(format!("Não foi possível criar a pasta «{name}» no celular")));
    }
    Ok(id)
}

fn upload_file(xfer: &mut Xfer, dev: *mut MtpDevice, storage: u32, parent: u32, name: &str, path: &Path, mtime: i64) -> Result<u32, String> {
    let file = std::fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW)
        .open(path)
        .map_err(|e| io_err(format!("Não foi possível abrir {}: {e}", path.display())))?;
    let meta = file.metadata().map_err(|e| e.to_string())?;
    if !meta.is_file() {
        return Err(io_err("Tipo de arquivo não suportado"));
    }
    let size = meta.len();
    let cname = CString::new(name).map_err(|_| io_err("Nome inválido"))?;

    // SAFETY: new_file_t aloca a estrutura; filename vai por strdup porque destroy_file_t libera com free
    let entry = unsafe { LIBMTP_new_file_t() };
    if entry.is_null() {
        return Err(io_err("Sem memória"));
    }
    unsafe {
        (*entry).filename = libc::strdup(cname.as_ptr());
        (*entry).filesize = size;
        (*entry).parent_id = parent;
        (*entry).storage_id = storage;
        (*entry).filetype = FILETYPE_UNKNOWN;
        (*entry).modificationdate = mtime;
    }
    let base = xfer.done;
    let ctx = CbCtx { xfer: xfer as *mut Xfer, base };
    // SAFETY: `file`, `entry` e `ctx` vivem durante a chamada
    let rc = unsafe { LIBMTP_Send_File_From_File_Descriptor(dev, file.as_raw_fd(), entry, Some(progress_cb), &ctx as *const CbCtx as *const c_void) };
    let new_id = unsafe { (*entry).item_id };
    // SAFETY: estrutura criada por new_file_t acima; não é usada depois
    unsafe { destroy_entry(entry) };

    if cancelled() {
        if new_id != 0 {
            unsafe { LIBMTP_Delete_Object(dev, new_id) };
        }
        return Err(io_err("Operação cancelada"));
    }
    if rc != 0 || new_id == 0 {
        if new_id != 0 {
            unsafe { LIBMTP_Delete_Object(dev, new_id) };
        }
        return Err(io_err(format!("O aparelho recusou «{name}». Confira o espaço livre e o cabo.")));
    }
    // Confere o tamanho que o aparelho guardou antes de dar o envio por concluído
    let meta_ptr = unsafe { LIBMTP_Get_Filemetadata(dev, new_id) };
    let remote_size = if meta_ptr.is_null() { None } else { Some(unsafe { (*meta_ptr).filesize }) };
    if !meta_ptr.is_null() {
        unsafe { destroy_entry(meta_ptr) };
    }
    if remote_size != Some(size) {
        unsafe { LIBMTP_Delete_Object(dev, new_id) };
        return Err(io_err(format!("«{name}» chegou incompleto no celular; a origem foi mantida")));
    }
    xfer.done = base + size;
    xfer.progress(false);
    Ok(new_id)
}

/// Libera uma estrutura de arquivo da libmtp
unsafe fn destroy_entry(entry: *mut super::mtp::FileEntry) {
    unsafe extern "C" {
        fn LIBMTP_destroy_file_t(file: *mut super::mtp::FileEntry);
    }
    unsafe { LIBMTP_destroy_file_t(entry) };
}

/// Envia um nó. Devolve o id do objeto criado no topo e se tudo foi enviado
fn upload_node(xfer: &mut Xfer, dev: *mut MtpDevice, storage: u32, parent: u32, name: &str, node: &LNode, move_after: bool) -> Result<u32, String> {
    if cancelled() {
        return Err(io_err("Operação cancelada"));
    }
    match node {
        LNode::File { path, mtime, .. } => {
            let id = upload_file(xfer, dev, storage, parent, name, path, *mtime)?;
            if move_after {
                // O tamanho já foi conferido no celular; só então a origem local é apagada
                let _ = std::fs::remove_file(path);
            }
            Ok(id)
        }
        LNode::Dir { path, children, .. } => {
            let folder = create_remote_folder(dev, storage, parent, name)?;
            for child in children {
                if let Err(e) = upload_node(xfer, dev, storage, folder, child.name(), child, move_after) {
                    return Err(e);
                }
            }
            if move_after {
                // Só remove a pasta local se ficou vazia (nada novo é apagado por engano)
                let _ = std::fs::remove_dir(path);
            }
            Ok(folder)
        }
    }
}

/// `--mtp-push <dev> <storage> <pasta_no_celular|/> <copy|move> <caminho_local>...`
pub fn push(device: &str, storage: &str, dest_rel: &str, mode: &str, locals: &[&str]) -> Result<(), String> {
    let id = parse_device_id(device).ok_or_else(|| io_err("Aparelho inválido"))?;
    let storage: u32 = storage.parse().map_err(|_| io_err("Armazenamento inválido"))?;
    let dest_segs = split_dir(dest_rel).ok_or_else(|| io_err("Pasta de destino inválida"))?;
    let move_after = mode == "move";
    if locals.is_empty() {
        return Err(io_err("Nada para copiar"));
    }
    for l in locals {
        require_absolute(l).map_err(|e| e.to_string())?;
        if !Path::new(l).exists() && std::fs::symlink_metadata(l).is_err() {
            return Err(io_err(format!("Origem não encontrada: {l}")));
        }
        // Mover apaga a origem local: pasta com disco montado dentro esvaziaria esse outro disco
        if move_after && Path::new(l).is_dir() && contains_mount(Path::new(l)) {
            return Err(io_err("A pasta contém um ponto de montagem (disco ou compartilhamento); copie em vez de mover"));
        }
    }

    let mut nodes = Vec::new();
    let mut count = 0usize;
    let mut skipped = 0u64;
    for l in locals {
        match build_local(Path::new(l), 0, &mut count, &mut skipped)? {
            Some(n) => nodes.push(n),
            None => {} // já contado por build_local
        }
    }
    if nodes.is_empty() {
        return Err(io_err("Nada que possa ser enviado (links e arquivos especiais são ignorados)"));
    }

    let _redirect = StdoutToStderr::new();
    if let Some(r) = &_redirect {
        OUT_FD.store(r.original_fd(), Ordering::Relaxed);
    }
    init_once();
    install_cancel_handler();
    let _lock = lock_session(LOCK_WAIT).ok_or_else(|| io_err("O aparelho está ocupado em outra operação. Tente de novo."))?;

    with_device(id, |dev| -> Result<(), String> {
        let (dest_id, existing) = descend(dev, storage, &dest_segs).map_err(kind_text)?;
        let mut taken: HashSet<String> = existing.iter().map(|(_, n, ..)| n.to_lowercase()).collect();

        let total: u64 = nodes.iter().map(LNode::size).sum();
        let mut xfer = Xfer::new(total, nodes.len());
        xfer.skipped = skipped;
        emit(json!({ "event": "start", "mode": if move_after { "move" } else { "copy" }, "total": total, "items": nodes.len(), "dest": dest_rel }));

        for (i, node) in nodes.iter().enumerate() {
            xfer.index = i;
            let name = unique_remote_name(&taken, node.name(), node.is_dir());
            taken.insert(name.to_lowercase());
            xfer.name = name.clone();
            xfer.progress(true);
            // Em falha, o que já foi criado no celular para este item fica; o cancelamento limpa só o arquivo em curso
            upload_node(&mut xfer, dev, storage, dest_id, &name, node, move_after)?;
        }
        xfer.progress(true);
        emit(json!({
            "event": "done",
            "paths": Vec::<String>::new(),
            "bytes": xfer.done,
            "seconds": xfer.started.elapsed().as_secs_f64(),
            "skipped": xfer.skipped,
        }));
        Ok(())
    })
    .map_err(kind_text)?
}

// ── Dentro do celular: copiar ou mover entre pastas ─────────────────────────

/// `--mtp-relocate <dev> <storage> <pasta_destino|/> <copy|move> <caminho_no_celular>...`
pub fn relocate(device: &str, storage: &str, dest_rel: &str, mode: &str, rels: &[&str]) -> Result<(), String> {
    let id = parse_device_id(device).ok_or_else(|| io_err("Aparelho inválido"))?;
    let storage: u32 = storage.parse().map_err(|_| io_err("Armazenamento inválido"))?;
    let dest_segs = split_dir(dest_rel).ok_or_else(|| io_err("Pasta de destino inválida"))?;
    let is_move = mode == "move";
    let mut segs_list = Vec::new();
    for rel in rels {
        let segs = split_rel(rel).ok_or_else(|| io_err("Caminho inválido no celular"))?;
        // Pasta dentro de si mesma: o destino não pode estar no caminho da origem
        if dest_segs.len() >= segs.len() && dest_segs[..segs.len()] == segs[..] {
            return Err(io_err("Não é possível copiar ou mover uma pasta para dentro dela mesma"));
        }
        segs_list.push(segs);
    }
    if segs_list.is_empty() {
        return Err(io_err("Nada para copiar"));
    }

    let _redirect = StdoutToStderr::new();
    if let Some(r) = &_redirect {
        OUT_FD.store(r.original_fd(), Ordering::Relaxed);
    }
    init_once();
    install_cancel_handler();
    let _lock = lock_session(LOCK_WAIT).ok_or_else(|| io_err("O aparelho está ocupado em outra operação. Tente de novo."))?;

    with_device(id, |dev| -> Result<(), String> {
        let (dest_id, existing) = descend(dev, storage, &dest_segs).map_err(kind_text)?;
        let taken: HashSet<String> = existing.iter().map(|(_, n, ..)| n.to_lowercase()).collect();

        let mut rows = Vec::new();
        for segs in &segs_list {
            rows.push(resolve(dev, storage, segs)?);
        }
        let total: u64 = rows.iter().map(|r| r.3).sum();
        let mut xfer = Xfer::new(total, rows.len());
        emit(json!({ "event": "start", "mode": if is_move { "move" } else { "copy" }, "total": total, "items": rows.len(), "dest": dest_rel }));

        for (i, (item_id, name, _, size, _)) in rows.iter().enumerate() {
            if cancelled() {
                return Err(io_err("Operação cancelada"));
            }
            if taken.contains(&name.to_lowercase()) {
                return Err(io_err(format!("Já existe «{name}» na pasta de destino")));
            }
            xfer.index = i;
            xfer.name = name.clone();
            xfer.progress(true);
            // SAFETY: `dev` válido na sessão; ids vieram da listagem desta mesma sessão
            let rc = unsafe {
                if is_move {
                    LIBMTP_Move_Object(dev, *item_id, storage, dest_id)
                } else {
                    LIBMTP_Copy_Object(dev, *item_id, storage, dest_id)
                }
            };
            if rc != 0 {
                return Err(io_err("Este aparelho não aceita copiar/mover dentro dele. Copie para o computador e envie de volta."));
            }
            xfer.done += *size;
        }
        xfer.progress(true);
        emit(json!({
            "event": "done",
            "paths": Vec::<String>::new(),
            "bytes": xfer.done,
            "seconds": xfer.started.elapsed().as_secs_f64(),
            "skipped": 0,
        }));
        Ok(())
    })
    .map_err(kind_text)?
}

// ── Apagar no celular ───────────────────────────────────────────────────────

/// `--mtp-delete <dev> <storage> <caminho_no_celular>...`: exclusão permanente (o Android não tem lixeira MTP).
/// Cada caminho é resolvido por nome na mesma sessão; pastas saem com o conteúdo (o aparelho apaga recursivo).
pub fn delete(device: &str, storage: &str, rels: &[&str]) -> Result<usize, String> {
    let id = parse_device_id(device).ok_or_else(|| io_err("Aparelho inválido"))?;
    let storage: u32 = storage.parse().map_err(|_| io_err("Armazenamento inválido"))?;
    let mut segs_list = Vec::new();
    for rel in rels {
        segs_list.push(split_rel(rel).ok_or_else(|| io_err("Caminho inválido no celular"))?);
    }
    if segs_list.is_empty() {
        return Err(io_err("Nada para apagar"));
    }

    let _redirect = StdoutToStderr::new();
    init_once();
    let _lock = lock_session(LOCK_WAIT).ok_or_else(|| io_err("O aparelho está ocupado em outra operação. Tente de novo."))?;

    with_device(id, |dev| -> Result<usize, String> {
        // Resolve tudo antes de apagar qualquer coisa: um caminho errado não deixa a operação pela metade
        let mut ids = Vec::new();
        for segs in &segs_list {
            ids.push(resolve(dev, storage, segs)?);
        }
        let mut deleted = 0usize;
        for (item_id, name, ..) in &ids {
            // SAFETY: `dev` válido na sessão; o id veio da listagem desta mesma sessão
            if unsafe { LIBMTP_Delete_Object(dev, *item_id) } != 0 {
                return Err(io_err(format!("O aparelho não deixou apagar «{name}» (pode estar em uso ou protegido)")));
            }
            deleted += 1;
        }
        Ok(deleted)
    })
    .map_err(kind_text)?
}

// ── Renomear, nova pasta e cache de "abrir" ─────────────────────────────────

fn clean_name(name: &str) -> Result<String, String> {
    let name = name.trim();
    super::file_ops::validate_file_name(name).map_err(|e| e.to_string())?;
    if !valid_folder_name(name) || name == "." || name == ".." {
        return Err(io_err("Nome inválido"));
    }
    Ok(name.to_string())
}

/// `--mtp-rename <dev> <storage> <caminho_no_celular> <novo_nome>`
pub fn rename(device: &str, storage: &str, rel: &str, new_name: &str) -> Result<String, String> {
    let id = parse_device_id(device).ok_or_else(|| io_err("Aparelho inválido"))?;
    let storage: u32 = storage.parse().map_err(|_| io_err("Armazenamento inválido"))?;
    let segs = split_rel(rel).ok_or_else(|| io_err("Caminho inválido no celular"))?;
    let new_name = clean_name(new_name)?;

    let _redirect = StdoutToStderr::new();
    init_once();
    let _lock = lock_session(LOCK_WAIT).ok_or_else(|| io_err("O aparelho está ocupado em outra operação. Tente de novo."))?;

    with_device(id, |dev| -> Result<String, String> {
        let (_, siblings) = descend(dev, storage, &segs[..segs.len() - 1]).map_err(kind_text)?;
        let old = segs[segs.len() - 1];
        let Some((item_id, ..)) = siblings.iter().find(|(_, n, ..)| n == old) else {
            return Err(kind_text("path_not_found"));
        };
        if siblings.iter().any(|(_, n, ..)| n.to_lowercase() == new_name.to_lowercase() && n != old) {
            return Err(io_err(format!("Já existe «{new_name}» nesta pasta")));
        }
        let cname = CString::new(new_name.clone()).map_err(|_| io_err("Nome inválido"))?;
        // SAFETY: `dev` válido; a estrutura vem de Get_Filemetadata e é liberada logo depois
        let rc = unsafe {
            let entry = LIBMTP_Get_Filemetadata(dev, *item_id);
            if entry.is_null() {
                return Err(kind_text("path_not_found"));
            }
            let rc = LIBMTP_Set_File_Name(dev, entry, cname.as_ptr());
            destroy_entry(entry);
            rc
        };
        if rc != 0 {
            return Err(io_err("O aparelho não deixou renomear (item protegido ou em uso)"));
        }
        Ok(new_name)
    })
    .map_err(kind_text)?
}

/// `--mtp-mkdir <dev> <storage> <pasta_pai|/> <nome>`: cria a pasta; se o nome existe, acrescenta (1), (2)…
pub fn mkdir(device: &str, storage: &str, parent_rel: &str, name: &str) -> Result<String, String> {
    let id = parse_device_id(device).ok_or_else(|| io_err("Aparelho inválido"))?;
    let storage: u32 = storage.parse().map_err(|_| io_err("Armazenamento inválido"))?;
    let parent = split_dir(parent_rel).ok_or_else(|| io_err("Pasta inválida"))?;
    let name = clean_name(name)?;

    let _redirect = StdoutToStderr::new();
    init_once();
    let _lock = lock_session(LOCK_WAIT).ok_or_else(|| io_err("O aparelho está ocupado em outra operação. Tente de novo."))?;

    with_device(id, |dev| -> Result<String, String> {
        let (parent_id, rows) = descend(dev, storage, &parent).map_err(kind_text)?;
        let taken: HashSet<String> = rows.iter().map(|(_, n, ..)| n.to_lowercase()).collect();
        let final_name = unique_remote_name(&taken, &name, true);
        create_remote_folder(dev, storage, parent_id, &final_name)?;
        Ok(final_name)
    })
    .map_err(kind_text)?
}

/// Apaga as cópias temporárias de arquivos abertos do celular (rodado ao iniciar o Kappa)
pub fn clean_open_cache() {
    let Some(base) = dirs::runtime_dir() else { return };
    let dir = base.join("kappa").join("mtp-open");
    if let Ok(m) = std::fs::symlink_metadata(&dir) {
        if m.is_dir() {
            let _ = std::fs::remove_dir_all(&dir);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rel_paths_reject_dots_and_empty() {
        assert_eq!(split_rel("Roms/megadrive/a.md"), Some(vec!["Roms", "megadrive", "a.md"]));
        assert_eq!(split_rel("/Roms//x/"), Some(vec!["Roms", "x"]));
        assert_eq!(split_rel(""), None);
        assert_eq!(split_rel("/"), None);
        assert_eq!(split_rel("a/../b"), None);
        assert_eq!(split_rel("./a"), None);
        assert_eq!(split_dir("/"), Some(vec![]));
        assert_eq!(split_dir("Download"), Some(vec!["Download"]));
        assert_eq!(split_dir("a/.."), None);
    }

    #[test]
    fn hostile_device_names_become_safe_local_names() {
        assert_eq!(local_name("a/b"), Some("a_b".to_string()));
        assert_eq!(local_name("  x  "), Some("x".to_string()));
        assert_eq!(local_name(".."), None);
        assert_eq!(local_name("."), None);
        assert_eq!(local_name(""), None);
        assert_eq!(local_name("a\nb"), Some("a_b".to_string()));
        assert_eq!(local_name(&"x".repeat(300)), None);
    }

    #[test]
    fn unique_remote_names_follow_the_local_convention() {
        let mut taken: HashSet<String> = HashSet::new();
        assert_eq!(unique_remote_name(&taken, "foto.jpg", false), "foto.jpg");
        taken.insert("foto.jpg".into());
        assert_eq!(unique_remote_name(&taken, "foto.jpg", false), "foto (1).jpg");
        taken.insert("foto (1).jpg".into());
        assert_eq!(unique_remote_name(&taken, "FOTO.jpg", false), "FOTO (2).jpg");
        taken.insert("docs".into());
        assert_eq!(unique_remote_name(&taken, "docs", true), "docs (1)");
        taken.insert("semext".into());
        assert_eq!(unique_remote_name(&taken, "semext", false), "semext (1)");
        taken.insert(".bashrc".into());
        assert_eq!(unique_remote_name(&taken, ".bashrc", false), ".bashrc (1)");
    }

    #[test]
    fn local_tree_skips_links_and_counts_them() {
        let base = std::env::temp_dir().join(format!("kappa-mtp-tree-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&base);
        std::fs::create_dir_all(base.join("sub")).unwrap();
        std::fs::write(base.join("a.txt"), b"abc").unwrap();
        std::fs::write(base.join("sub/b.txt"), b"hello").unwrap();
        std::os::unix::fs::symlink("/etc/passwd", base.join("link")).unwrap();

        let (mut count, mut skipped) = (0usize, 0u64);
        let node = build_local(&base, 0, &mut count, &mut skipped).unwrap().unwrap();
        assert_eq!(node.size(), 8);
        assert_eq!(skipped, 1, "o link simbólico é pulado e contado");
        let _ = std::fs::remove_dir_all(&base);
    }

    #[test]
    fn invalid_arguments_fail_before_touching_the_device() {
        assert!(pull("zz", "1", "/tmp", "copy", &["a"]).is_err());
        assert!(pull("3:6", "x", "/tmp", "copy", &["a"]).is_err());
        assert!(pull("3:6", "1", "relativo", "copy", &["a"]).is_err());
        assert!(pull("3:6", "1", "/tmp", "copy", &["a/../b"]).is_err());
        assert!(push("3:6", "1", "..", "copy", &["/tmp/x"]).is_err());
        assert!(push("3:6", "1", "/", "copy", &["relativo"]).is_err());
        assert!(relocate("3:6", "1", "Roms/megadrive", "move", &["Roms"]).is_err(), "pasta dentro dela mesma");
        assert!(delete("zz", "1", &["a"]).is_err());
        assert!(delete("3:6", "1", &["a/../b"]).is_err());
        assert!(delete("3:6", "1", &[]).is_err());
        assert!(rename("3:6", "1", "a/b", "x/y").is_err());
        assert!(rename("3:6", "1", "a/b", "..").is_err());
        assert!(mkdir("3:6", "1", "/", "").is_err());
        assert!(mkdir("zz", "1", "/", "ok").is_err());
    }
}
