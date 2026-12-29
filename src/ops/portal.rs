//! Portal `FileChooser` (`org.freedesktop.impl.portal.FileChooser`): outros apps pedem
//! "abrir/salvar" e o Kappa mostra sua própria janela como seletor.
//!
//! O serviço D-Bus só abre a janela do seletor e devolve caminhos já validados pelo usuário;
//! nunca lê o conteúdo dos arquivos escolhidos. A janela responde rodando
//! `--picker-reply <token> ...`, que grava um arquivo curto em `$XDG_RUNTIME_DIR/kappa/picker/`.

use std::collections::HashMap;
use std::io::Write;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use zbus::OwnedVariant;

use super::file_ops::{invalid, require_absolute, validate_file_name};

const BUS_NAME: &str = "org.freedesktop.impl.portal.desktop.kappa";
const SERVICE_PATH: &str = "/org/freedesktop/portal/desktop";
const REQUEST_INTERFACE: &str = "org.freedesktop.impl.portal.Request";
const TARGET_LINE: &str = "org.freedesktop.impl.portal.FileChooser";
const MAX_PER_MINUTE: usize = 30;
const MAX_REPLY_BYTES: u64 = 1_048_576;
const IDLE_EXIT: Duration = Duration::from_secs(60);
const PICKER_TIMEOUT: Duration = Duration::from_secs(30 * 60);
const MAX_FILTERS: usize = 64;
const INSTALLED_PORTAL: &str = "/usr/share/xdg-desktop-portal/portals/kappa.portal";

/// Um filtro do portal: nome + padrões (tipo 0 = glob) e mimes (tipo 1).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Filter {
    pub name: String,
    pub patterns: Vec<String>,
    pub mimes: Vec<String>,
    pub entries: Vec<(u32, String)>,
}

/// O que o chamador do portal pediu, já traduzido para o contrato do seletor (KAPPA_PICKER).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PickerRequest {
    pub mode: String,
    pub multiple: bool,
    pub directory: bool,
    pub title: String,
    pub accept_label: String,
    pub current_folder: String,
    pub current_name: String,
    pub filters: Vec<Filter>,
    pub current_filter: usize,
}

fn clone_variant(v: &OwnedVariant) -> Option<OwnedVariant> {
    v.try_clone().ok()
}

fn opt_string(opts: &HashMap<String, OwnedVariant>, key: &str) -> String {
    match opts.get(key).and_then(clone_variant) {
        Some(v) => <&str>::try_from(&v).map(str::to_string).unwrap_or_default(),
        None => String::new(),
    }
}

fn opt_bool(opts: &HashMap<String, OwnedVariant>, key: &str) -> bool {
    match opts.get(key).and_then(clone_variant) {
        Some(v) => bool::try_from(v).unwrap_or(false),
        None => false,
    }
}

/// `filters` do portal: `a(sa(us))` (tipo 0 = glob, 1 = mime). Entrada malformada é ignorada.
pub fn parse_filters(value: &OwnedVariant) -> Vec<Filter> {
    let Some(v) = clone_variant(value) else { return Vec::new() };
    let Ok(raw): Result<Vec<(String, Vec<(u32, String)>)>, _> = v.try_into() else {
        return Vec::new();
    };
    let mut out: Vec<Filter> = Vec::new();
    for (name, entries) in raw.into_iter().take(MAX_FILTERS) {
        if name.is_empty() || name.chars().any(|c| c.is_control()) || name.len() > 256 {
            continue;
        }
        let mut f = Filter { name, patterns: Vec::new(), mimes: Vec::new(), entries: Vec::new() };
        for (kind, pat) in entries.into_iter().take(512) {
            if pat.is_empty() || pat.len() > 512 || pat.chars().any(|c| c.is_control()) {
                continue;
            }
            match kind {
                0 => f.patterns.push(pat.clone()),
                1 => f.mimes.push(pat.clone()),
                _ => continue,
            }
            f.entries.push((kind, pat));
        }
        if !f.entries.is_empty() {
            out.push(f);
        }
    }
    out
}

/// `current_filter` do portal: `(sa(us))`. Casa com um filtro da lista; sem casamento, 0.
pub fn parse_current_filter(value: &OwnedVariant, filters: &[Filter]) -> usize {
    let Some(v) = clone_variant(value) else { return 0 };
    let Ok((name, entries)): Result<(String, Vec<(u32, String)>), _> = v.try_into() else {
        return 0;
    };
    filters
        .iter()
        .position(|f| f.name == name && f.entries == entries)
        .unwrap_or(0)
}

/// `current_folder` do portal: `ay` com bytes terminados em NUL. Inválido ou não absoluto vira "".
pub fn parse_current_folder(value: &OwnedVariant) -> String {
    let Some(v) = clone_variant(value) else { return String::new() };
    let Ok(mut bytes): Result<Vec<u8>, _> = v.try_into() else { return String::new() };
    while matches!(bytes.last(), Some(0)) {
        bytes.pop();
    }
    match String::from_utf8(bytes) {
        Ok(s) if s.starts_with('/') && !s.contains('\0') => s,
        _ => String::new(),
    }
}

fn request_from_options(mode: &str, title: String, options: HashMap<String, OwnedVariant>) -> PickerRequest {
    let filters = options.get("filters").map(parse_filters).unwrap_or_default();
    let current_filter = options
        .get("current_filter")
        .map(|v| parse_current_filter(v, &filters))
        .unwrap_or(0);
    let current_folder = options
        .get("current_folder")
        .map(parse_current_folder)
        .unwrap_or_default();
    PickerRequest {
        mode: mode.to_string(),
        multiple: mode == "open" && opt_bool(&options, "multiple"),
        directory: mode == "open" && opt_bool(&options, "directory"),
        title,
        accept_label: opt_string(&options, "accept_label"),
        current_folder,
        current_name: opt_string(&options, "current_name"),
        filters,
        current_filter,
    }
}

/// JSON do contrato do seletor (env `KAPPA_PICKER`).
pub fn picker_json(req: &PickerRequest) -> String {
    let mode = if req.directory { "dir" } else { req.mode.as_str() };
    serde_json::json!({
        "mode": mode,
        "multiple": req.multiple,
        "title": req.title,
        "accept_label": req.accept_label,
        "current_folder": req.current_folder,
        "current_name": req.current_name,
        "filters": req.filters.iter().map(|f| serde_json::json!({
            "name": f.name, "patterns": f.patterns, "mimes": f.mimes,
        })).collect::<Vec<_>>(),
        "current_filter": req.current_filter,
    })
    .to_string()
}

/// Token do seletor: 32 hex aleatórios (16 bytes de `getrandom`). Sem RNG do kernel, falha fechado.
pub fn new_token() -> std::io::Result<String> {
    let mut buf = [0u8; 16];
    let mut filled = 0;
    while filled < buf.len() {
        // SAFETY: destinos são fatias válidas de `buf` pelo resto da chamada.
        let n = unsafe {
            libc::getrandom(
                buf[filled..].as_mut_ptr().cast::<libc::c_void>(),
                buf.len() - filled,
                0,
            )
        };
        if n > 0 {
            filled += n as usize;
        } else if n == 0 {
            return Err(invalid("Sem entropia para o token do seletor"));
        } else {
            let e = std::io::Error::last_os_error();
            if e.kind() != std::io::ErrorKind::Interrupted {
                return Err(e);
            }
        }
    }
    Ok(buf.iter().map(|b| format!("{b:02x}")).collect())
}

/// Token válido: exatamente 32 caracteres hexadecimais (nunca vira nome de caminho livre).
pub fn valid_token(token: &str) -> bool {
    token.len() == 32 && token.bytes().all(|b| b.is_ascii_hexdigit())
}

fn runtime_dir() -> std::io::Result<PathBuf> {
    match std::env::var_os("XDG_RUNTIME_DIR").filter(|v| !v.is_empty()).map(PathBuf::from) {
        Some(p) if p.is_absolute() => Ok(p),
        _ => Err(invalid("XDG_RUNTIME_DIR não definido")),
    }
}

fn picker_dir(runtime: &Path) -> PathBuf {
    runtime.join("kappa/picker")
}

fn picker_file(runtime: &Path, token: &str) -> PathBuf {
    picker_dir(runtime).join(format!("{token}.json"))
}

/// Um elo de `$XDG_RUNTIME_DIR/kappa[/picker]`: pasta real (não link) com modo 0700, ou cria com 0700.
fn ensure_private_dir(path: &Path) -> std::io::Result<()> {
    use std::os::unix::fs::DirBuilderExt;
    match std::fs::symlink_metadata(path) {
        Ok(m) => {
            if m.file_type().is_symlink() || !m.is_dir() || m.permissions().mode() & 0o777 != 0o700 {
                return Err(invalid("Diretório do seletor inválido (esperado pasta 0700 sem link)"));
            }
            Ok(())
        }
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
            std::fs::DirBuilder::new().mode(0o700).create(path)?;
            Ok(())
        }
        Err(e) => Err(e),
    }
}

fn ensure_picker_dir(runtime: &Path) -> std::io::Result<PathBuf> {
    ensure_private_dir(&runtime.join("kappa"))?;
    let dir = picker_dir(runtime);
    ensure_private_dir(&dir)?;
    Ok(dir)
}

fn remove_reply(runtime: &Path, token: &str) {
    let _ = std::fs::remove_file(picker_file(runtime, token));
}

/// Grava a resposta da janela em `$XDG_RUNTIME_DIR/kappa/picker/<token>.json` (0600, `O_EXCL`).
/// `args` são os argumentos depois do token: caminhos escolhidos, `--cancel` e `--filter <n>` opcionais.
pub fn picker_reply_in(runtime: &Path, token: &str, args: &[String]) -> std::io::Result<String> {
    if !valid_token(token) {
        return Err(invalid("Token inválido"));
    }
    let mut cancel = false;
    let mut filter: usize = 0;
    let mut paths: Vec<String> = Vec::new();
    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "--cancel" => cancel = true,
            "--filter" => {
                i += 1;
                filter = args.get(i).and_then(|s| s.parse().ok()).ok_or_else(|| invalid("Filtro inválido"))?;
            }
            other if other.starts_with("--filter=") => {
                filter = other["--filter=".len()..].parse().map_err(|_| invalid("Filtro inválido"))?;
            }
            other => paths.push(other.to_string()),
        }
        i += 1;
    }
    if !cancel && paths.is_empty() {
        return Err(invalid("Nenhum caminho e nem --cancel"));
    }
    use std::os::unix::fs::OpenOptionsExt;
    ensure_picker_dir(runtime)?;
    let json = serde_json::json!({ "cancel": cancel, "paths": paths, "filter": filter }).to_string();
    let mut f = std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .custom_flags(libc::O_NOFOLLOW)
        .open(picker_file(runtime, token))?;
    f.write_all(json.as_bytes())?;
    f.sync_all()?;
    Ok(serde_json::json!({ "ok": true }).to_string())
}

/// `--picker-reply <token> ...`: como `picker_reply_in`, com o runtime dir do ambiente.
pub fn picker_reply(token: &str, args: &[String]) -> std::io::Result<String> {
    picker_reply_in(&runtime_dir()?, token, args)
}

/// Lê e apaga o arquivo de resposta do seletor: abre com `O_NOFOLLOW | O_NONBLOCK` (um FIFO
/// plantado não trava), exige arquivo regular de até 1 MiB e remove o nome assim que abre.
/// Nada ali pode ser confiado: o chamador revalida tudo.
fn read_reply(runtime: &Path, token: &str) -> Option<serde_json::Value> {
    use std::io::Read;
    use std::os::unix::fs::OpenOptionsExt;
    let path = picker_file(runtime, token);
    let mut f = match std::fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(&path)
    {
        Ok(f) => f,
        Err(_) => {
            remove_reply(runtime, token);
            return None;
        }
    };
    let _ = std::fs::remove_file(&path);
    let meta = f.metadata().ok()?;
    if !meta.is_file() || meta.len() > MAX_REPLY_BYTES {
        return None;
    }
    let mut buf = Vec::new();
    (&mut f).take(MAX_REPLY_BYTES + 1).read_to_end(&mut buf).ok()?;
    if buf.len() as u64 > MAX_REPLY_BYTES {
        return None;
    }
    serde_json::from_slice(&buf).ok()
}

/// Checa o tipo de `path` sem seguir link no componente final.
fn check_final_type(path: &Path, directory: bool) -> std::io::Result<()> {
    let meta = std::fs::symlink_metadata(path).map_err(|_| invalid("O item não existe"))?;
    if meta.file_type().is_symlink() {
        return Err(invalid("Link não é aceito"));
    }
    if directory {
        if !meta.is_dir() {
            return Err(invalid("Não é uma pasta"));
        }
    } else if !meta.is_file() {
        return Err(invalid("Não é um arquivo"));
    }
    Ok(())
}

/// Canonicaliza a pasta pai (ancestrais podem ser link, ex.: home) e junta o nome final,
/// revalidando o alvo sem seguir link no fim. Devolve o caminho canônico.
fn canonical_child(path: &Path, directory: bool) -> std::io::Result<PathBuf> {
    let parent = path.parent().map(Path::to_path_buf).unwrap_or_else(|| path.to_path_buf());
    let mut out = std::fs::canonicalize(&parent).map_err(|_| invalid("A pasta não existe"))?;
    if let Some(name) = path.file_name() {
        out.push(name);
    }
    check_final_type(&out, directory)?;
    Ok(out)
}

/// Checagem final de um caminho escolhido: absoluto, sem NUL, existe e não é link
/// (`symlink_metadata`: a checagem não segue o link), do tipo esperado.
fn checked_entry(raw: &str, directory: bool) -> std::io::Result<PathBuf> {
    if raw.is_empty() || raw.len() > 4096 {
        return Err(invalid("Caminho inválido"));
    }
    require_absolute(raw)?;
    let path = PathBuf::from(raw);
    check_final_type(&path, directory)?;
    canonical_child(&path, directory)
}

/// Valida a resposta de OpenFile: caminhos existentes (arquivo regular, ou pasta se `directory`).
pub fn validate_open_paths(paths: &[String], multiple: bool, directory: bool) -> std::io::Result<Vec<PathBuf>> {
    if paths.is_empty() || (!multiple && paths.len() > 1) {
        return Err(invalid("Quantidade de itens inválida"));
    }
    paths.iter().map(|p| checked_entry(p, directory)).collect()
}

/// Valida a resposta de SaveFile: um caminho cuja pasta pai existe (canonicalizada, então
/// ancestral em link vale) e cujo nome passa por `validate_file_name`. O destino final, se já
/// existir, precisa ser arquivo regular real: link (mesmo quebrado), pasta, FIFO ou device
/// recusam, para o chamador nunca escrever através de um link fora da pasta escolhida.
pub fn validate_save_path(paths: &[String]) -> std::io::Result<PathBuf> {
    if paths.len() != 1 {
        return Err(invalid("Salvar espera exatamente um caminho"));
    }
    let raw = &paths[0];
    if raw.is_empty() || raw.len() > 4096 {
        return Err(invalid("Caminho inválido"));
    }
    require_absolute(raw)?;
    let path = PathBuf::from(raw);
    let name = path.file_name().ok_or_else(|| invalid("Nome inválido"))?;
    validate_file_name(name.to_str().ok_or_else(|| invalid("Nome inválido"))?)?;
    let parent = path.parent().ok_or_else(|| invalid("Pasta inválida"))?;
    let mut out = std::fs::canonicalize(parent).map_err(|_| invalid("A pasta não existe"))?;
    if !out.is_dir() {
        return Err(invalid("A pasta não é uma pasta"));
    }
    out.push(name);
    match std::fs::symlink_metadata(&out) {
        Ok(m) if !m.file_type().is_symlink() && m.is_file() => Ok(out),
        Ok(_) => Err(invalid("Destino inválido")),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(out),
        Err(_) => Err(invalid("Destino inválido")),
    }
}

/// `file://` com cada segmento percent-encoded (espaço, `#`, `%`, acentos viram `%XX`).
pub fn path_to_uri(path: &Path) -> String {
    let mut out = String::from("file://");
    for (i, seg) in path.to_string_lossy().split('/').enumerate() {
        if i > 0 {
            out.push('/');
        }
        for b in seg.bytes() {
            let plain = b.is_ascii_alphanumeric() || matches!(b, b'-' | b'.' | b'_' | b'~');
            if plain {
                out.push(b as char);
            } else {
                out.push_str(&format!("%{b:02X}"));
            }
        }
    }
    out
}

fn results_dict(paths: &[PathBuf], filters: &[Filter], filter_idx: usize) -> HashMap<String, OwnedVariant> {
    let mut out: HashMap<String, OwnedVariant> = HashMap::new();
    let uris: Vec<String> = paths.iter().map(|p| path_to_uri(p)).collect();
    if let Ok(v) = OwnedVariant::try_from(zbus::Variant::from(uris)) {
        out.insert("uris".to_string(), v);
    }
    if let Some(f) = filters.get(filter_idx) {
        let value: zbus::Variant = zbus::Variant::from((f.name.clone(), f.entries.clone()));
        if let Ok(v) = OwnedVariant::try_from(value) {
            out.insert("current_filter".to_string(), v);
        }
    }
    out
}

fn launcher() -> PathBuf {
    match std::env::var_os("KAPPA_LAUNCHER") {
        Some(p) if Path::new(&p).is_absolute() => PathBuf::from(p),
        _ => PathBuf::from("/usr/bin/kappa-file-manager"),
    }
}

/// Estado compartilhado entre o serviço e o objeto `Request` de um seletor aberto.
/// O cancelamento viaja por `Notify`; quem mata o processo é sempre o dono do `Child`
/// (`kill` + `wait` no mesmo handle), nunca um PID solto que pode ter sido reciclado.
struct LivePicker {
    closed: AtomicBool,
    notify: tokio::sync::Notify,
}

impl LivePicker {
    fn request_close(&self) {
        self.closed.store(true, Ordering::SeqCst);
        self.notify.notify_waiters();
    }

    fn is_closed(&self) -> bool {
        self.closed.load(Ordering::SeqCst)
    }
}

#[derive(Debug, PartialEq, Eq)]
enum WaitOutcome {
    Exited,
    Closed,
    TimedOut,
}

/// Espera o filho terminar, o `Close()` chegar ou o timeout estourar. Todo caminho mata
/// (quando preciso) e colhe o filho antes de voltar.
async fn wait_for_child(child: &mut tokio::process::Child, live: &LivePicker) -> WaitOutcome {
    let notified = live.notify.notified();
    tokio::pin!(notified);
    if live.is_closed() {
        let _ = child.kill().await;
        let _ = child.wait().await;
        return WaitOutcome::Closed;
    }
    tokio::select! {
        waited = tokio::time::timeout(PICKER_TIMEOUT, child.wait()) => {
            match waited {
                Err(_) => {
                    let _ = child.kill().await;
                    let _ = child.wait().await;
                    WaitOutcome::TimedOut
                }
                Ok(_) if live.is_closed() => WaitOutcome::Closed,
                Ok(_) => WaitOutcome::Exited,
            }
        }
        _ = &mut notified => {
            let _ = child.kill().await;
            let _ = child.wait().await;
            WaitOutcome::Closed
        }
    }
}

/// `Close()` pode chegar antes, durante ou depois do `wait`: a saída por ociosidade
/// só vale sem seletor ativo e sem chamada recente.
fn should_exit_idle(active: bool, idle_for: Duration) -> bool {
    !active && idle_for > IDLE_EXIT
}

/// `org.freedesktop.impl.portal.Request` no handle da chamada: `Close()` mata a janela do seletor.
struct PortalRequest {
    live: Arc<LivePicker>,
}

#[zbus::interface(name = "org.freedesktop.impl.portal.Request")]
impl PortalRequest {
    fn close(&self) {
        self.live.request_close();
    }
}

struct Portal {
    active: Arc<AtomicBool>,
    starts: Mutex<Vec<Instant>>,
    last_call: Arc<Mutex<Instant>>,
}

impl Portal {
    fn touch(&self) {
        *self.last_call.lock().unwrap() = Instant::now();
    }

    /// Um seletor por vez e no máximo 30 por minuto; o resto responde 2 (erro).
    fn begin(&self) -> bool {
        if self.active.swap(true, Ordering::SeqCst) {
            return false;
        }
        let mut v = self.starts.lock().unwrap();
        v.retain(|t| t.elapsed() < Duration::from_secs(60));
        if v.len() >= MAX_PER_MINUTE {
            self.active.store(false, Ordering::SeqCst);
            return false;
        }
        v.push(Instant::now());
        true
    }

    fn end(&self) {
        self.active.store(false, Ordering::SeqCst);
        self.touch();
    }

    async fn run_picker(
        &self,
        conn: &zbus::Connection,
        handle: zbus::ObjectPath<'_>,
        req: PickerRequest,
    ) -> (u32, HashMap<String, OwnedVariant>) {
        self.touch();
        if !self.begin() {
            return (2, HashMap::new());
        }
        let live = Arc::new(LivePicker { closed: AtomicBool::new(false), notify: tokio::sync::Notify::new() });
        let _ = conn
            .object_server()
            .at(handle.clone(), PortalRequest { live: live.clone() })
            .await;
        let runtime = match runtime_dir() {
            Ok(rt) => rt,
            Err(_) => {
                let _ = conn.object_server().remove::<PortalRequest, _>(handle.clone()).await;
                self.end();
                return (2, HashMap::new());
            }
        };
        let token = match new_token() {
            Ok(t) => t,
            Err(_) => {
                let _ = conn.object_server().remove::<PortalRequest, _>(handle.clone()).await;
                self.end();
                return (2, HashMap::new());
            }
        };
        let start = if Path::new(&req.current_folder).is_absolute() && !req.current_folder.is_empty() {
            req.current_folder.clone()
        } else {
            dirs::home_dir().map(|h| h.to_string_lossy().to_string()).unwrap_or_else(|| "/".to_string())
        };
        let spawned = tokio::process::Command::new(launcher())
            .env("KAPPA_PICKER", picker_json(&req))
            .env("KAPPA_PICKER_TOKEN", &token)
            .env("KAPPA_START", &start)
            .stdin(std::process::Stdio::null())
            .stdout(std::process::Stdio::null())
            .stderr(std::process::Stdio::null())
            .spawn();
        let mut child = match spawned {
            Ok(c) => c,
            Err(_) => {
                remove_reply(&runtime, &token);
                let _ = conn.object_server().remove::<PortalRequest, _>(handle.clone()).await;
                self.end();
                return (2, HashMap::new());
            }
        };
        let waited = wait_for_child(&mut child, &live).await;
        let (code, results) = match waited {
            WaitOutcome::Exited => match read_reply(&runtime, &token) {
                None => (1, HashMap::new()),
                Some(reply) => self.finish_reply(&req, &reply),
            },
            WaitOutcome::Closed | WaitOutcome::TimedOut => (2, HashMap::new()),
        };
        // Nenhum caminho (timeout, Close, erro) deixa <token>.json para trás.
        remove_reply(&runtime, &token);
        // O frontend espera o sinal Response no objeto Request; o retorno da chamada leva o mesmo código.
        let emitter = zbus::object_server::SignalEmitter::new(conn, handle.clone());
        if let Ok(emitter) = emitter {
            let _ = emitter.emit(REQUEST_INTERFACE, "Response", &(code, &results)).await;
        }
        let _ = conn.object_server().remove::<PortalRequest, _>(handle.clone()).await;
        self.end();
        (code, results)
    }

    fn finish_reply(&self, req: &PickerRequest, reply: &serde_json::Value) -> (u32, HashMap<String, OwnedVariant>) {
        if reply.get("cancel").and_then(|v| v.as_bool()).unwrap_or(false) {
            return (1, HashMap::new());
        }
        let Some(paths) = reply.get("paths").and_then(|v| v.as_array()) else {
            return (2, HashMap::new());
        };
        let paths: Vec<String> = paths.iter().filter_map(|p| p.as_str().map(str::to_string)).collect();
        if paths.len() != reply["paths"].as_array().map(Vec::len).unwrap_or(usize::MAX) {
            return (2, HashMap::new());
        }
        let filter_idx = reply.get("filter").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
        if !req.filters.is_empty() && filter_idx >= req.filters.len() {
            return (2, HashMap::new());
        }
        let checked = if req.mode == "save" {
            validate_save_path(&paths).map(|p| vec![p])
        } else {
            validate_open_paths(&paths, req.multiple, req.directory)
        };
        match checked {
            Ok(paths) => (0, results_dict(&paths, &req.filters, filter_idx)),
            Err(_) => (2, HashMap::new()),
        }
    }
}

#[zbus::interface(name = "org.freedesktop.impl.portal.FileChooser")]
impl Portal {
    async fn open_file(
        &self,
        #[zbus(connection)] conn: &zbus::Connection,
        handle: zbus::ObjectPath<'_>,
        _app_id: String,
        _parent_window: String,
        title: String,
        options: HashMap<String, OwnedVariant>,
    ) -> (u32, HashMap<String, OwnedVariant>) {
        let req = request_from_options("open", title, options);
        self.run_picker(conn, handle, req).await
    }

    async fn save_file(
        &self,
        #[zbus(connection)] conn: &zbus::Connection,
        handle: zbus::ObjectPath<'_>,
        _app_id: String,
        _parent_window: String,
        title: String,
        options: HashMap<String, OwnedVariant>,
    ) -> (u32, HashMap<String, OwnedVariant>) {
        let req = request_from_options("save", title, options);
        self.run_picker(conn, handle, req).await
    }

    /// Vários arquivos de uma vez para salvar: não suportado (2).
    async fn save_files(
        &self,
        _handle: zbus::ObjectPath<'_>,
        _app_id: String,
        _parent_window: String,
        _title: String,
        _options: HashMap<String, OwnedVariant>,
    ) -> (u32, HashMap<String, OwnedVariant>) {
        self.touch();
        (2, HashMap::new())
    }
}

fn portal_conf_dir(base: &Path) -> PathBuf {
    base.join("xdg-desktop-portal")
}

/// Valor de uma linha `FileChooser` (aceita espaços ao redor do `=`).
fn target_line_value(line: &str) -> Option<String> {
    let rest = line.trim().strip_prefix(TARGET_LINE)?;
    let rest = rest.trim_start().strip_prefix('=')?;
    Some(rest.trim().to_string())
}

/// Valor atual da linha do Kappa num `portals.conf` (None = linha ausente).
fn target_value(content: &str) -> Option<String> {
    content.lines().find_map(target_line_value)
}

/// Troca o valor da linha do Kappa, preservando o resto do arquivo (inclusive comentários).
/// Se a linha não existe, entra na seção `[preferred]` (criada no fim se não houver).
fn set_target_line(content: &str, value: &str) -> String {
    let prefix = format!("{TARGET_LINE}=");
    let chunks: Vec<&str> = content.split_inclusive('\n').collect();
    fn bare(c: &str) -> &str {
        c.strip_suffix('\n').unwrap_or(c)
    }
    let mut out = String::with_capacity(content.len() + 64);
    // Passada 1: a linha existe? Troca só a primeira ocorrência.
    if chunks.iter().any(|c| target_line_value(bare(c)).is_some()) {
        let mut done = false;
        for chunk in chunks {
            let eol = if chunk.ends_with('\n') { "\n" } else { "" };
            if !done && target_line_value(bare(chunk)).is_some() {
                out.push_str(&prefix);
                out.push_str(value);
                out.push_str(eol);
                done = true;
            } else {
                out.push_str(chunk);
            }
        }
        return out;
    }
    // Passada 2: sem linha, entra logo após o cabeçalho [preferred].
    let mut done = false;
    for chunk in chunks {
        out.push_str(chunk);
        if !done && bare(chunk).trim() == "[preferred]" {
            if !chunk.ends_with('\n') {
                out.push('\n');
            }
            out.push_str(&prefix);
            out.push_str(value);
            out.push('\n');
            done = true;
        }
    }
    if !done {
        if !out.is_empty() && !out.ends_with('\n') {
            out.push('\n');
        }
        out.push_str("[preferred]\n");
        out.push_str(&prefix);
        out.push_str(value);
        out.push('\n');
    }
    out
}

/// Remove a linha do Kappa; se sobrar só a seção `[preferred]` vazia, ela sai junto.
fn remove_target_line(content: &str) -> String {
    let mut lines: Vec<String> = content.lines().map(str::to_string).collect();
    lines.retain(|l| target_line_value(l).is_none());
    if lines.iter().all(|l| l.trim().is_empty() || l.trim() == "[preferred]") {
        return String::new();
    }
    let mut out = lines.join("\n");
    if content.ends_with('\n') && !out.is_empty() {
        out.push('\n');
    }
    out
}

/// Grava `data` sem seguir links e sem deixar arquivo pela metade (modo explícito).
fn write_atomic_mode(dest: &Path, data: &str, mode: u32) -> std::io::Result<()> {
    use std::os::unix::fs::OpenOptionsExt;
    // O rename substituiria um symlink do usuário por arquivo comum: recusa.
    if std::fs::symlink_metadata(dest).map(|m| m.file_type().is_symlink()).unwrap_or(false) {
        return Err(invalid("Destino é um link simbólico; recuso substituí-lo"));
    }
    let dir = dest.parent().ok_or_else(|| invalid("Destino inválido"))?;
    std::fs::create_dir_all(dir)?;
    let tmp = dir.join(format!(".kappa-tmp-{}", std::process::id()));
    let _ = std::fs::remove_file(&tmp);
    let mut f = std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(mode)
        .custom_flags(libc::O_NOFOLLOW)
        .open(&tmp)?;
    f.write_all(data.as_bytes())?;
    f.sync_all()?;
    std::fs::rename(&tmp, dest)
}

fn conf_base() -> std::io::Result<PathBuf> {
    match std::env::var_os("XDG_CONFIG_HOME").filter(|v| !v.is_empty()).map(PathBuf::from) {
        Some(p) if p.is_absolute() => Ok(p),
        _ => dirs::home_dir().map(|h| h.join(".config")).ok_or_else(|| invalid("HOME não definido")),
    }
}

/// Arquivos `*portals.conf` reais (symlink de dotfile fica de fora: o rename o destruiria).
fn existing_conf_files(dir: &Path) -> Vec<PathBuf> {
    let mut files: Vec<PathBuf> = Vec::new();
    if let Ok(rd) = std::fs::read_dir(dir) {
        for e in rd.flatten() {
            let name = e.file_name().to_string_lossy().to_string();
            let is_file = std::fs::symlink_metadata(e.path()).map(|m| m.is_file()).unwrap_or(false);
            if name.ends_with("portals.conf") && is_file {
                files.push(e.path());
            }
        }
    }
    files.sort();
    files
}

fn has_symlink_conf(dir: &Path) -> bool {
    let Ok(rd) = std::fs::read_dir(dir) else { return false };
    rd.flatten().any(|e| {
        e.file_name().to_string_lossy().ends_with("portals.conf")
            && std::fs::symlink_metadata(e.path()).map(|m| m.file_type().is_symlink()).unwrap_or(false)
    })
}

fn backup_path() -> std::io::Result<PathBuf> {
    Ok(super::integration::config_dir()?.join("previous-portal"))
}

/// Lê o backup validando cada entrada: chave precisa ser nome simples `*portals.conf`
/// (nunca `../x` nem absoluto) e valor não pode ter controle (nada de injetar linha/qubra no INI).
fn load_backup(path: &Path) -> std::collections::BTreeMap<String, Option<String>> {
    let bad_value = |s: &str| s.len() > 4096 || s.chars().any(|c| c.is_control());
    std::fs::read_to_string(path)
        .ok()
        .and_then(|t| serde_json::from_str::<serde_json::Value>(&t).ok())
        .and_then(|v| v.as_object().cloned())
        .map(|m| {
            m.into_iter()
                .filter(|(k, _)| validate_file_name(k).is_ok() && k.ends_with("portals.conf"))
                .filter_map(|(k, v)| match v.as_str() {
                    Some(s) if bad_value(s) => None,
                    Some(s) => Some((k, Some(s.to_string()))),
                    None if v.is_null() => Some((k, None)),
                    None => None,
                })
                .collect()
        })
        .unwrap_or_default()
}

/// `active`: alguma linha `FileChooser` dos `*portals.conf` do usuário aponta para `kappa`.
fn portal_active_in(base: &Path) -> bool {
    existing_conf_files(&portal_conf_dir(base)).iter().any(|f| {
        std::fs::read_to_string(f)
            .ok()
            .and_then(|c| target_value(&c))
            .map(|v| v.split(';').any(|p| p.trim() == "kappa"))
            .unwrap_or(false)
    })
}

/// `--portal-status-json` -> `{"ok":true,"active":bool,"installed":bool}`.
pub fn portal_status() -> String {
    portal_status_in(&conf_base().unwrap_or_else(|_| PathBuf::from("/nonexistent")), Path::new(INSTALLED_PORTAL))
}

fn portal_status_in(base: &Path, installed: &Path) -> String {
    serde_json::json!({
        "ok": true,
        "active": portal_active_in(base),
        "installed": installed.is_file(),
    })
    .to_string()
}

/// Reinicia o frontend do portal (sem shell; falha não é erro, só vira `"restarted":false`).
fn try_restart_portal() -> bool {
    std::process::Command::new("systemctl")
        .args(["--user", "try-restart", "xdg-desktop-portal.service"])
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .status()
        .map(|s| s.success())
        .unwrap_or(false)
}

/// `--set-portal`: aponta `org.freedesktop.impl.portal.FileChooser` para `kappa` em cada
/// `*portals.conf` do usuário (ou cria `portals.conf`), guardando o valor anterior por arquivo.
/// Recusa se o `kappa.portal` do pacote não estiver instalado.
pub fn set_portal() -> std::io::Result<String> {
    set_portal_in(&conf_base()?, &backup_path()?, Path::new(INSTALLED_PORTAL), true)
}

fn set_portal_in(base: &Path, backup: &Path, installed: &Path, restart: bool) -> std::io::Result<String> {
    if !installed.is_file() {
        return Err(invalid(&format!(
            "Portal do Kappa não instalado ({INSTALLED_PORTAL}); instale o pacote kappa-file-manager primeiro"
        )));
    }
    let dir = portal_conf_dir(base);
    if has_symlink_conf(&dir) {
        return Err(invalid("Um *portals.conf é link simbólico (dotfile); troque pelo arquivo real antes de --set-portal"));
    }
    let mut files = existing_conf_files(&dir);
    let created_name = "portals.conf";
    if files.is_empty() {
        std::fs::create_dir_all(&dir)?;
        files.push(dir.join(created_name));
    }
    let mut map = load_backup(backup);
    for file in &files {
        let name = file.file_name().unwrap().to_string_lossy().to_string();
        let content = std::fs::read_to_string(file).unwrap_or_default();
        // "kappa" já é nosso: guardar como anterior faria o unset restaurar "kappa" para sempre.
        let prev = target_value(&content)
            .filter(|v| !v.split(';').any(|p| p.trim() == "kappa"));
        map.entry(name).or_insert(prev);
        write_atomic_mode(file, &set_target_line(&content, "kappa"), 0o644)?;
    }
    let json = serde_json::json!(map).to_string();
    write_atomic_mode(backup, &json, 0o600)?;
    let restarted = restart && try_restart_portal();
    Ok(serde_json::json!({
        "ok": true,
        "active": portal_active_in(base),
        "restarted": restarted,
        "message": "O Kappa agora é o seletor de arquivos padrão (portal FileChooser).",
    })
    .to_string())
}

/// `--unset-portal`: restaura exatamente o valor anterior de cada arquivo e apaga o backup.
pub fn unset_portal() -> std::io::Result<String> {
    unset_portal_in(&conf_base()?, &backup_path()?, true)
}

fn unset_portal_in(base: &Path, backup: &Path, restart: bool) -> std::io::Result<String> {
    let dir = portal_conf_dir(base);
    let map = load_backup(backup);
    for (name, prev) in &map {
        let file = dir.join(name);
        if std::fs::symlink_metadata(&file).map(|m| m.file_type().is_symlink()).unwrap_or(false) {
            continue;
        }
        let Ok(content) = std::fs::read_to_string(&file) else { continue };
        match prev {
            Some(v) => write_atomic_mode(&file, &set_target_line(&content, v), 0o644)?,
            None => {
                let restored = remove_target_line(&content);
                if restored.is_empty() {
                    let _ = std::fs::remove_file(&file);
                } else {
                    write_atomic_mode(&file, &restored, 0o644)?;
                }
            }
        }
    }
    let _ = std::fs::remove_file(backup);
    let restarted = restart && try_restart_portal();
    Ok(serde_json::json!({
        "ok": true,
        "active": portal_active_in(base),
        "restarted": restarted,
        "message": "O Kappa deixou de ser o seletor de arquivos padrão.",
    })
    .to_string())
}

/// Serviço do portal: assume `org.freedesktop.impl.portal.desktop.kappa` e sai após 60 s ocioso.
pub async fn run_portal_service() -> zbus::Result<()> {
    let last_call = Arc::new(Mutex::new(Instant::now()));
    let active = Arc::new(AtomicBool::new(false));
    let iface = Portal {
        active: active.clone(),
        starts: Mutex::new(Vec::new()),
        last_call: last_call.clone(),
    };
    let _conn = zbus::connection::Builder::session()
        .name(BUS_NAME)
        .serve_at(SERVICE_PATH, iface)
        .build()
        .await?;
    loop {
        tokio::time::sleep(Duration::from_secs(5)).await;
        // Nunca sai no meio de um seletor aberto (o usuário pode levar até 30 min escolhendo).
        if should_exit_idle(active.load(Ordering::SeqCst), last_call.lock().unwrap().elapsed()) {
            return Ok(());
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::PermissionsExt;

    fn temp_dir(tag: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("kappa-portal-{tag}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        d
    }

    fn ov(v: zbus::Variant<'static>) -> OwnedVariant {
        OwnedVariant::try_from(v).unwrap()
    }

    #[test]
    fn parses_filters_current_filter_and_folder() {
        let raw = vec![
            (
                "Imagens".to_string(),
                vec![(0u32, "*.png".to_string()), (0, "*.jpg".to_string()), (1, "image/*".to_string())],
            ),
            ("Texto".to_string(), vec![(1u32, "text/plain".to_string())]),
        ];
        let filters = parse_filters(&ov(zbus::Variant::from(raw.clone())));
        assert_eq!(filters.len(), 2);
        assert_eq!(filters[0].patterns, vec!["*.png", "*.jpg"]);
        assert_eq!(filters[0].mimes, vec!["image/*"]);
        assert_eq!(filters[1].mimes, vec!["text/plain"]);

        let cur = ov(zbus::Variant::from(raw[1].clone()));
        assert_eq!(parse_current_filter(&cur, &filters), 1);
        let other = ov(zbus::Variant::from(("Nada".to_string(), vec![(0u32, "*.x".to_string())])));
        assert_eq!(parse_current_filter(&other, &filters), 0);

        let folder = ov(zbus::Variant::from(b"/tmp/fotos\0".to_vec()));
        assert_eq!(parse_current_folder(&folder), "/tmp/fotos");
        let rel = ov(zbus::Variant::from(b"relativo\0".to_vec()));
        assert_eq!(parse_current_folder(&rel), "");
        let bad = ov(zbus::Variant::from(42u32));
        assert!(parse_filters(&bad).is_empty());
        assert_eq!(parse_current_folder(&bad), "");
    }

    #[test]
    fn picker_json_matches_the_contract() {
        let req = PickerRequest {
            mode: "open".into(),
            multiple: true,
            directory: false,
            title: "Escolha".into(),
            accept_label: "Abrir".into(),
            current_folder: "/tmp".into(),
            current_name: "a.txt".into(),
            filters: vec![Filter {
                name: "Imagens".into(),
                patterns: vec!["*.png".into()],
                mimes: vec!["image/*".into()],
                entries: vec![(0, "*.png".into()), (1, "image/*".into())],
            }],
            current_filter: 0,
        };
        let v: serde_json::Value = serde_json::from_str(&picker_json(&req)).unwrap();
        assert_eq!(v["mode"], "open");
        assert_eq!(v["multiple"], true);
        assert_eq!(v["current_folder"], "/tmp");
        assert_eq!(v["filters"][0]["patterns"][0], "*.png");
        assert_eq!(v["filters"][0]["mimes"][0], "image/*");
        assert_eq!(v["current_filter"], 0);
    }

    #[test]
    fn validates_open_and_save_replies() {
        let dir = temp_dir("replies");
        let file = dir.join("a b.txt");
        std::fs::write(&file, "x").unwrap();
        let sub = dir.join("sub");
        std::fs::create_dir(&sub).unwrap();
        let link = dir.join("link");
        std::os::unix::fs::symlink(&file, &link).unwrap();
        let s = |p: &Path| p.to_string_lossy().to_string();

        assert_eq!(validate_open_paths(&[s(&file)], false, false).unwrap(), vec![std::fs::canonicalize(&file).unwrap()]);
        assert!(validate_open_paths(&[s(&file), s(&file)], false, false).is_err(), "multiple=false com 2");
        assert!(validate_open_paths(&[s(&file), s(&sub)], true, false).is_err(), "pasta no modo arquivo");
        assert_eq!(validate_open_paths(&[s(&sub)], false, true).unwrap(), vec![std::fs::canonicalize(&sub).unwrap()]);
        for bad in ["relativo/x", "", "a\0b"] {
            assert!(validate_open_paths(&[bad.to_string()], true, false).is_err(), "deveria rejeitar {bad:?}");
        }
        assert!(validate_open_paths(&[s(&dir.join("nao-existe"))], true, false).is_err());
        assert!(validate_open_paths(&[s(&link)], true, false).is_err(), "link não é seguido");

        assert_eq!(validate_save_path(&[s(&dir.join("novo.txt"))]).unwrap(), std::fs::canonicalize(&dir).unwrap().join("novo.txt"));
        // ALTO-1: destino já existente como link/pasta/FIFO recusa; arquivo regular passa
        assert_eq!(validate_save_path(&[s(&file)]).unwrap(), std::fs::canonicalize(&file).unwrap());
        assert!(validate_save_path(&[s(&link)]).is_err(), "save sobre symlink recusado");
        assert!(validate_save_path(&[s(&sub)]).is_err(), "save sobre pasta recusado");
        let dangling = dir.join("quebrado");
        std::os::unix::fs::symlink(dir.join("nao-existe"), &dangling).unwrap();
        assert!(validate_save_path(&[s(&dangling)]).is_err(), "save sobre symlink quebrado recusado");
        assert!(validate_save_path(&[format!("{}/..", dir.display())]).is_err(), "nome .. recusado");
        assert!(validate_save_path(&[s(&dir.join("com\nquebra.txt"))]).is_err(), "controle no nome recusado");
        assert!(validate_save_path(&[s(&dir.join("pasta-que-nao-existe/novo.txt"))]).is_err());
        assert!(validate_save_path(&["relativo.txt".to_string()]).is_err());
        assert!(validate_save_path(&[]).is_err());
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn encodes_uris_per_segment() {
        assert_eq!(path_to_uri(Path::new("/tmp/a b#c%河.txt")), "file:///tmp/a%20b%23c%25%E6%B2%B3.txt");
        assert_eq!(path_to_uri(Path::new("/tmp/plain-name_1.txt")), "file:///tmp/plain-name_1.txt");
    }

    #[test]
    fn picker_reply_checks_token_and_writes_once() {
        let rt = temp_dir("reply");
        assert!(picker_reply_in(&rt, "00", &["--cancel".into()]).is_err(), "token curto recusado");
        assert!(picker_reply_in(&rt, &"g".repeat(32), &["--cancel".into()]).is_err(), "não-hex recusado");
        let token = "a".repeat(32);
        assert!(valid_token(&token));
        let fresh = new_token().unwrap();
        assert_eq!(fresh.len(), 32);
        assert!(valid_token(&fresh) && fresh != "0".repeat(32));
        picker_reply_in(&rt, &token, &["/tmp/x.txt".into(), "--filter".into(), "2".into()]).unwrap();
        let file = picker_file(&rt, &token);
        let v: serde_json::Value = serde_json::from_str(&std::fs::read_to_string(&file).unwrap()).unwrap();
        assert_eq!(v["paths"][0], "/tmp/x.txt");
        assert_eq!(v["filter"], 2);
        assert_eq!(v["cancel"], false);
        assert_eq!(std::fs::metadata(&file).unwrap().permissions().mode() & 0o777, 0o600);
        assert_eq!(std::fs::metadata(picker_dir(&rt)).unwrap().permissions().mode() & 0o777, 0o700);
        assert!(picker_reply_in(&rt, &token, &["--cancel".into()]).is_err(), "segunda resposta recusada (O_EXCL)");
        let token2 = "b".repeat(32);
        picker_reply_in(&rt, &token2, &["--cancel".into()]).unwrap();
        let v2: serde_json::Value = serde_json::from_str(&std::fs::read_to_string(picker_file(&rt, &token2)).unwrap()).unwrap();
        assert_eq!(v2["cancel"], true);
        let _ = std::fs::remove_dir_all(&rt);
    }

    #[test]
    fn set_unset_portal_preserves_everything_else() {
        let base = temp_dir("conf");
        let dir = portal_conf_dir(&base);
        std::fs::create_dir_all(&dir).unwrap();
        let original = "# meu portal\n[preferred]\norg.freedesktop.impl.portal.FileChooser=gtk\norg.freedesktop.impl.portal.ScreenCast=gnome\n";
        std::fs::write(dir.join("portals.conf"), original).unwrap();
        let other = "[preferred]\norg.freedesktop.impl.portal.ScreenCast=gnome\n";
        std::fs::write(dir.join("extra-portals.conf"), other).unwrap();
        let installed = base.join("kappa.portal");
        std::fs::write(&installed, "[portal]\n").unwrap();
        let backup = base.join("kappa/previous-portal");

        // Sem o arquivo instalado, recusa sem tocar em nada
        assert!(set_portal_in(&base, &backup, &base.join("ausente.portal"), false).is_err());
        assert_eq!(std::fs::read_to_string(dir.join("portals.conf")).unwrap(), original);

        let msg = set_portal_in(&base, &backup, &installed, false).unwrap();
        let v: serde_json::Value = serde_json::from_str(&msg).unwrap();
        assert_eq!(v["active"], true);
        assert_eq!(v["restarted"], false);
        let got = std::fs::read_to_string(dir.join("portals.conf")).unwrap();
        assert!(got.contains("# meu portal\n"));
        assert!(got.contains("org.freedesktop.impl.portal.FileChooser=kappa\n"));
        assert!(got.contains("ScreenCast=gnome"));
        assert!(std::fs::read_to_string(dir.join("extra-portals.conf")).unwrap().contains("FileChooser=kappa"));
        assert_eq!(std::fs::metadata(&backup).unwrap().permissions().mode() & 0o777, 0o600);

        // Set de novo não sobrescreve o backup com "kappa"
        set_portal_in(&base, &backup, &installed, false).unwrap();
        let msg = unset_portal_in(&base, &backup, false).unwrap();
        let v: serde_json::Value = serde_json::from_str(&msg).unwrap();
        assert_eq!(v["active"], false);
        assert_eq!(std::fs::read_to_string(dir.join("portals.conf")).unwrap(), original, "restaura exatamente");
        assert_eq!(std::fs::read_to_string(dir.join("extra-portals.conf")).unwrap(), other);
        assert!(!backup.exists());
        let _ = std::fs::remove_dir_all(&base);
    }

    #[test]
    fn status_reads_temp_config() {
        let base = temp_dir("status");
        let missing = base.join("kappa.portal");
        let v: serde_json::Value = serde_json::from_str(&portal_status_in(&base, &missing)).unwrap();
        assert_eq!(v, serde_json::json!({ "ok": true, "active": false, "installed": false }));
        std::fs::write(&missing, "[portal]\n").unwrap();
        let dir = portal_conf_dir(&base);
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join("portals.conf"), "[preferred]\norg.freedesktop.impl.portal.FileChooser=kappa\n").unwrap();
        let v: serde_json::Value = serde_json::from_str(&portal_status_in(&base, &missing)).unwrap();
        assert_eq!(v["active"], true);
        assert_eq!(v["installed"], true);
        let _ = std::fs::remove_dir_all(&base);
    }

    #[test]
    fn canonicalizes_ancestor_symlinks_but_not_the_final_one() {
        let dir = temp_dir("ancestor");
        let real = dir.join("real");
        std::fs::create_dir(&real).unwrap();
        std::fs::write(real.join("alvo.txt"), "x").unwrap();
        let linkdir = dir.join("atalho");
        std::os::unix::fs::symlink(&real, &linkdir).unwrap();
        let via = linkdir.join("alvo.txt");
        let got = validate_open_paths(&[via.to_string_lossy().to_string()], false, false).unwrap();
        assert_eq!(got, vec![std::fs::canonicalize(real.join("alvo.txt")).unwrap()]);
        let saved = validate_save_path(&[linkdir.join("novo.txt").to_string_lossy().to_string()]).unwrap();
        assert_eq!(saved, std::fs::canonicalize(&real).unwrap().join("novo.txt"));
        // O componente final continua sem seguir link
        let finallink = real.join("finallink");
        std::os::unix::fs::symlink(real.join("alvo.txt"), &finallink).unwrap();
        assert!(validate_open_paths(&[finallink.to_string_lossy().to_string()], false, false).is_err());
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn idle_exit_never_fires_with_picker_active() {
        assert!(!should_exit_idle(true, Duration::from_secs(3600)));
        assert!(!should_exit_idle(false, Duration::from_secs(10)));
        assert!(should_exit_idle(false, Duration::from_secs(61)));
    }

    #[tokio::test]
    async fn close_before_or_during_wait_kills_and_reaps_child() {
        // Fecha já sinalizado antes do wait
        let live = Arc::new(LivePicker { closed: AtomicBool::new(false), notify: tokio::sync::Notify::new() });
        live.request_close();
        let mut child = tokio::process::Command::new("sleep").arg("30").spawn().unwrap();
        assert_eq!(wait_for_child(&mut child, &live).await, WaitOutcome::Closed);

        // Fecha no meio do wait: volta rápido e o filho já foi colhido
        let live = Arc::new(LivePicker { closed: AtomicBool::new(false), notify: tokio::sync::Notify::new() });
        let closer = live.clone();
        tokio::spawn(async move {
            tokio::time::sleep(Duration::from_millis(30)).await;
            closer.request_close();
        });
        let mut child = tokio::process::Command::new("sleep").arg("30").spawn().unwrap();
        let started = Instant::now();
        assert_eq!(wait_for_child(&mut child, &live).await, WaitOutcome::Closed);
        assert!(started.elapsed() < Duration::from_secs(5));
        let _status = child.wait().await.expect("filho já colhido: wait retorna o status guardado");

        // Saiu sozinho: Exited
        let live = Arc::new(LivePicker { closed: AtomicBool::new(false), notify: tokio::sync::Notify::new() });
        let mut child = tokio::process::Command::new("true").spawn().unwrap();
        assert_eq!(wait_for_child(&mut child, &live).await, WaitOutcome::Exited);
    }

    #[test]
    fn read_reply_rejects_fifo_symlink_and_oversize() {
        let rt = temp_dir("readreply");
        ensure_picker_dir(&rt).unwrap();
        let token = "c".repeat(32);
        let fifo = picker_file(&rt, &token);
        let st = std::process::Command::new("mkfifo").arg(&fifo).status().unwrap();
        assert!(st.success());
        assert!(read_reply(&rt, &token).is_none(), "FIFO não trava nem é lido");
        assert!(!fifo.exists(), "FIFO removido");

        let big = picker_file(&rt, &token);
        std::fs::write(&big, "x".repeat(1_048_577)).unwrap();
        assert!(read_reply(&rt, &token).is_none(), "acima de 1 MiB recusa");
        assert!(!big.exists());

        let target = rt.join("real.json");
        std::fs::write(&target, "{\"cancel\":true}").unwrap();
        std::os::unix::fs::symlink(&target, &big).unwrap();
        assert!(read_reply(&rt, &token).is_none(), "symlink recusado (O_NOFOLLOW)");
        assert!(!big.exists(), "o link é removido, o alvo fica");
        assert!(target.exists());
        let _ = std::fs::remove_dir_all(&rt);
    }

    #[test]
    fn picker_reply_refuses_bad_runtime_dirs() {
        // kappa como symlink
        let rt = temp_dir("baddir");
        let elsewhere = temp_dir("elsewhere");
        std::os::unix::fs::symlink(&elsewhere, rt.join("kappa")).unwrap();
        assert!(picker_reply_in(&rt, &"a".repeat(32), &["--cancel".into()]).is_err());
        let _ = std::fs::remove_dir_all(&rt);
        let _ = std::fs::remove_dir_all(&elsewhere);

        // kappa/picker pré-existente com modo aberto
        let rt = temp_dir("opend");
        std::fs::create_dir_all(picker_dir(&rt)).unwrap();
        assert!(picker_reply_in(&rt, &"a".repeat(32), &["--cancel".into()]).is_err(), "0755 recusado");
        let _ = std::fs::remove_dir_all(&rt);
    }

    #[test]
    fn backup_load_validates_keys_and_values() {
        let dir = temp_dir("backup");
        let path = dir.join("previous-portal");
        std::fs::write(&path, "{\"../evil-portals.conf\":\"gtk\",\"ok-portals.conf\":\"gtk\\ninjetado\",\"good-portals.conf\":\"gnome\",\"null-portals.conf\":null,\"/abs-portals.conf\":\"x\"}").unwrap();
        let map = load_backup(&path);
        assert_eq!(map.len(), 2);
        assert_eq!(map["good-portals.conf"], Some("gnome".to_string()));
        assert_eq!(map["null-portals.conf"], None);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn spaced_key_is_found_replaced_once_and_kappa_backup_is_null() {
        let spaced = "[preferred]\norg.freedesktop.impl.portal.FileChooser = gtk \norg.freedesktop.impl.portal.ScreenCast=gnome\n";
        assert_eq!(target_value(spaced).as_deref(), Some("gtk"));
        let got = set_target_line(spaced, "kappa");
        assert_eq!(got.matches("FileChooser").count(), 1, "sem linha duplicada");
        assert!(got.contains("FileChooser=kappa"));

        // Arquivo já em kappa sem backup: anterior vira null e o unset remove a linha
        let base = temp_dir("already");
        let pdir = portal_conf_dir(&base);
        std::fs::create_dir_all(&pdir).unwrap();
        std::fs::write(pdir.join("portals.conf"), "[preferred]\norg.freedesktop.impl.portal.FileChooser=kappa\norg.freedesktop.impl.portal.ScreenCast=gnome\n").unwrap();
        let installed = base.join("kappa.portal");
        std::fs::write(&installed, "[portal]\n").unwrap();
        let backup = base.join("kappa/previous-portal");
        set_portal_in(&base, &backup, &installed, false).unwrap();
        let saved: serde_json::Value = serde_json::from_str(&std::fs::read_to_string(&backup).unwrap()).unwrap();
        assert_eq!(saved["portals.conf"], serde_json::Value::Null);
        unset_portal_in(&base, &backup, false).unwrap();
        let after = std::fs::read_to_string(pdir.join("portals.conf")).unwrap();
        assert!(!after.contains("FileChooser"), "unset remove a linha: {after}");
        assert!(after.contains("ScreenCast=gnome"));
        let _ = std::fs::remove_dir_all(&base);
    }

    #[test]
    fn set_portal_refuses_symlinked_conf() {
        let base = temp_dir("symconf");
        let pdir = portal_conf_dir(&base);
        std::fs::create_dir_all(&pdir).unwrap();
        let real = base.join("real-portals.conf");
        let content = "[preferred]\norg.freedesktop.impl.portal.FileChooser=gtk\n";
        std::fs::write(&real, content).unwrap();
        std::os::unix::fs::symlink(&real, pdir.join("portals.conf")).unwrap();
        let installed = base.join("kappa.portal");
        std::fs::write(&installed, "[portal]\n").unwrap();
        assert!(set_portal_in(&base, &base.join("kappa/previous-portal"), &installed, false).is_err());
        assert_eq!(std::fs::read_to_string(&real).unwrap(), content, "alvo do link intacto");
        let _ = std::fs::remove_dir_all(&base);
    }
}
