//! Celulares em modo MTP (transferência de arquivos), via libmtp chamada direto por FFI.
//! Só leitura: lista os aparelhos, os storages e as pastas/arquivos. Nada é gravado nem baixado.
//! Ids de dispositivo são `<bus>:<devnum>` e são validados antes de chegar à libmtp; ids de
//! storage e de item são u32. Nomes vindos do aparelho são só texto de exibição, nunca viram caminho.

use std::ffi::{CStr, c_char, c_int, c_void};
use std::sync::Once;

use serde_json::{Value, json};

/// Pasta-pai usada pela libmtp para listar a raiz de um storage
pub(super) const FOLDER_ROOT: u32 = 0xffff_ffff;
/// Teto de itens por pasta (evita JSON gigante em pasta com milhares de arquivos)
const MAX_ITEMS: usize = 2000;
/// Teto de storages por aparelho
const MAX_STORAGES: usize = 64;
/// Profundidade máxima de pastas aceita numa navegação
pub(super) const MAX_DEPTH: usize = 64;
/// Tentativas de listar uma pasta quando o aparelho responde com erro
const LIST_ATTEMPTS: u32 = 3;

// Layouts espelham libmtp.h (mesma ordem e tipos). Só o prefixo usado de mtpdevice é declarado.
#[repr(C)]
pub struct DeviceEntry {
    vendor: *mut c_char,
    vendor_id: u16,
    product: *mut c_char,
    product_id: u16,
    device_flags: u32,
}

#[repr(C)]
pub struct RawDevice {
    device_entry: DeviceEntry,
    bus_location: u32,
    devnum: u8,
}

#[repr(C)]
pub struct MtpDevice {
    object_bitsize: u8,
    params: *mut c_void,
    usbinfo: *mut c_void,
    storage: *mut Storage,
}

#[repr(C)]
pub struct Storage {
    id: u32,
    storage_type: u16,
    filesystem_type: u16,
    access_capability: u16,
    max_capacity: u64,
    free_space_bytes: u64,
    free_space_objects: u64,
    description: *mut c_char,
    volume_identifier: *mut c_char,
    next: *mut Storage,
    prev: *mut Storage,
}

#[repr(C)]
pub struct FileEntry {
    pub(super) item_id: u32,
    pub(super) parent_id: u32,
    pub(super) storage_id: u32,
    pub(super) filename: *mut c_char,
    pub(super) filesize: u64,
    pub(super) modificationdate: i64,
    pub(super) filetype: c_int,
    pub(super) next: *mut FileEntry,
}

const LIBMTP_ERROR_NONE: c_int = 0;
const LIBMTP_FILETYPE_FOLDER: c_int = 0;
/// Bit `DEVICE_FLAG_FORCE_RESET_ON_CLOSE` da libmtp: faz `LIBMTP_Release_Device` chamar
/// `libusb_reset_device()`, o que derruba a sessão de compartilhamento MTP em celulares Android/HyperOS
/// a cada comando curto do Kappa.
const DEVICE_FLAG_FORCE_RESET_ON_CLOSE: u32 = 0x1000_0000;

/// Prefixo de `struct _PTP_USB` (`libusb1-glue.h`, 64-bit) até o `LIBMTP_raw_device_t` embutido em `0x58`.
/// Validado em tempo de execução pelos campos `(vendor_id, product_id, bus_location, devnum)` antes de tocar `device_flags`.
#[cfg(target_pointer_width = "64")]
#[repr(C)]
struct PtpUsb {
    _prefix: [u8; 0x58],
    rawdevice: RawDevice,
}

/// Desliga `DEVICE_FLAG_FORCE_RESET_ON_CLOSE` em `dev->usbinfo` (a libmtp religa `0x18008106` ao detectar
/// `"android.com"` durante `LIBMTP_Open_Raw_Device_Uncached`). Só escreve se a assinatura do `RawDevice` bater.
unsafe fn disarm_reset_on_close_usbinfo(usbinfo: *mut c_void, expected: (u16, u16, u32, u8)) -> bool {
    #[cfg(target_pointer_width = "64")]
    {
        if usbinfo.is_null() {
            return false;
        }
        // SAFETY: `usbinfo` aponta para `PTP_USB` (0x80 bytes) alocado pela libmtp; conferimos os 4 campos antes de alterar
        let usb = unsafe { &mut *usbinfo.cast::<PtpUsb>() };
        let actual = (
            usb.rawdevice.device_entry.vendor_id,
            usb.rawdevice.device_entry.product_id,
            usb.rawdevice.bus_location,
            usb.rawdevice.devnum,
        );
        if actual == expected {
            usb.rawdevice.device_entry.device_flags &= !DEVICE_FLAG_FORCE_RESET_ON_CLOSE;
            return true;
        }
    }
    #[cfg(not(target_pointer_width = "64"))]
    let _ = (usbinfo, expected);
    false
}

/// Callback de progresso da libmtp: devolver diferente de zero cancela a transferência
pub(super) type ProgressFn = Option<unsafe extern "C" fn(u64, u64, *const c_void) -> c_int>;

/// Tipo "desconhecido" da libmtp (LIBMTP_FILETYPE_UNKNOWN): o aparelho decide pela extensão
pub(super) const FILETYPE_UNKNOWN: c_int = 44;

#[link(name = "mtp")]
unsafe extern "C" {
    fn LIBMTP_Set_Debug(level: c_int);
    fn LIBMTP_Init();
    fn LIBMTP_Detect_Raw_Devices(devices: *mut *mut RawDevice, numdevs: *mut c_int) -> c_int;
    fn LIBMTP_Open_Raw_Device_Uncached(raw: *mut RawDevice) -> *mut MtpDevice;
    fn LIBMTP_Release_Device(device: *mut MtpDevice);
    fn LIBMTP_Get_Storage(device: *mut MtpDevice, sortby: c_int) -> c_int;
    fn LIBMTP_Get_Files_And_Folders(device: *mut MtpDevice, storage_id: u32, parent_id: u32) -> *mut FileEntry;
    fn LIBMTP_destroy_file_t(file: *mut FileEntry);
    fn LIBMTP_Get_Errorstack(device: *mut MtpDevice) -> *mut c_void;
    fn LIBMTP_Clear_Errorstack(device: *mut MtpDevice);
    pub(super) fn LIBMTP_new_file_t() -> *mut FileEntry;
    pub(super) fn LIBMTP_Get_Filemetadata(device: *mut MtpDevice, id: u32) -> *mut FileEntry;
    pub(super) fn LIBMTP_Create_Folder(device: *mut MtpDevice, name: *mut c_char, parent_id: u32, storage_id: u32) -> u32;
    pub(super) fn LIBMTP_Set_File_Name(device: *mut MtpDevice, file: *mut FileEntry, name: *const c_char) -> c_int;
    pub(super) fn LIBMTP_Delete_Object(device: *mut MtpDevice, id: u32) -> c_int;
    pub(super) fn LIBMTP_Move_Object(device: *mut MtpDevice, id: u32, storage_id: u32, parent_id: u32) -> c_int;
    pub(super) fn LIBMTP_Copy_Object(device: *mut MtpDevice, id: u32, storage_id: u32, parent_id: u32) -> c_int;
    pub(super) fn LIBMTP_Get_File_To_File_Descriptor(device: *mut MtpDevice, id: u32, fd: c_int, cb: ProgressFn, data: *const c_void) -> c_int;
    pub(super) fn LIBMTP_Send_File_From_File_Descriptor(device: *mut MtpDevice, fd: c_int, file: *mut FileEntry, cb: ProgressFn, data: *const c_void) -> c_int;
}

static INIT: Once = Once::new();

/// Copia string que pertence à estrutura da libmtp (não libera)
pub(super) unsafe fn borrow_string(ptr: *mut c_char) -> String {
    if ptr.is_null() {
        return String::new();
    }
    // SAFETY: ponteiro válido enquanto a estrutura dona estiver viva
    unsafe { CStr::from_ptr(ptr) }.to_string_lossy().trim().to_string()
}

/// Id estável de um dispositivo USB: barramento e número
pub fn device_id(bus: u32, devnum: u8) -> String {
    format!("{bus}:{devnum}")
}

/// Aceita só `<digitos>:<digitos>` (devnum cabe em u8); qualquer outra coisa é recusada
pub fn parse_device_id(text: &str) -> Option<(u32, u8)> {
    let (bus, dev) = text.split_once(':')?;
    let digits = |s: &str| !s.is_empty() && s.bytes().all(|b| b.is_ascii_digit());
    if !digits(bus) || !digits(dev) {
        return None;
    }
    Some((bus.parse().ok()?, dev.parse().ok()?))
}

/// Monta o JSON da lista de aparelhos. Campos sem nome viram `null`.
pub fn devices_value(devices: &[(String, Option<String>, Option<String>, Option<String>, u16, u16)]) -> Value {
    let list: Vec<Value> = devices
        .iter()
        .map(|(id, friendly, maker, model, vid, pid)| {
            json!({
                "id": id,
                "name": friendly,
                "manufacturer": maker,
                "model": model,
                "vendor_id": format!("{vid:04x}"),
                "product_id": format!("{pid:04x}"),
            })
        })
        .collect();
    json!({ "ok": true, "devices": list })
}

/// A libmtp escreve diagnóstico com printf em stdout, o que quebraria o JSON do QML.
/// Enquanto ela roda, stdout aponta para stderr; restaurado ao sair (inclusive em pânico).
pub(super) struct StdoutToStderr {
    saved: c_int,
}

impl StdoutToStderr {
    /// Descritor do stdout ORIGINAL: eventos JSON vão por ele enquanto o fd 1 aponta para o stderr
    pub(super) fn original_fd(&self) -> c_int {
        self.saved
    }

    pub(super) fn new() -> Option<Self> {
        // SAFETY: dup/dup2 nos descritores padrão do próprio processo; o original é guardado e restaurado
        unsafe {
            let saved = libc::dup(1);
            if saved < 0 {
                return None;
            }
            if libc::dup2(2, 1) < 0 {
                libc::close(saved);
                return None;
            }
            Some(Self { saved })
        }
    }
}

impl Drop for StdoutToStderr {
    fn drop(&mut self) {
        // SAFETY: descarrega o buffer C ainda apontando para stderr; depois restaura o stdout original
        unsafe {
            libc::fflush(std::ptr::null_mut());
            libc::dup2(self.saved, 1);
            libc::close(self.saved);
        }
    }
}

/// Inicialização única da libmtp, com diagnóstico desligado
pub(super) fn init_once() {
    INIT.call_once(|| unsafe {
        LIBMTP_Set_Debug(0);
        LIBMTP_Init();
    });
}

/// Trava de sessão entre processos: só um processo conversa com o aparelho por vez. Sem ela, a
/// atualização periódica da lista abriria o aparelho no meio de uma navegação ou cópia e o Android
/// derrubaria a sessão ("PTP Data Expected", dispositivo ocupado). A trava cai sozinha se o processo morrer.
pub(super) struct SessionLock {
    fd: c_int,
}

impl Drop for SessionLock {
    fn drop(&mut self) {
        if self.fd >= 0 {
            // SAFETY: fecha o descritor aberto em lock_session; fechar libera o flock
            unsafe { libc::close(self.fd) };
        }
    }
}

/// Pega a trava esperando até `wait`. Sem pasta de runtime, segue sem trava (não impede o uso).
pub(super) fn lock_session(wait: std::time::Duration) -> Option<SessionLock> {
    use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
    use std::os::unix::io::IntoRawFd;

    let Some(base) = dirs::runtime_dir() else {
        return Some(SessionLock { fd: -1 });
    };
    let dir = base.join("kappa");
    let _ = std::fs::DirBuilder::new().mode(0o700).create(&dir);
    let file = std::fs::OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .mode(0o600)
        .custom_flags(libc::O_NOFOLLOW | libc::O_CLOEXEC)
        .open(dir.join("mtp.lock"))
        .ok()?;
    let fd = file.into_raw_fd();
    let deadline = std::time::Instant::now() + wait;
    loop {
        // SAFETY: flock num descritor válido e próprio; não bloqueia (LOCK_NB) para respeitar o prazo
        if unsafe { libc::flock(fd, libc::LOCK_EX | libc::LOCK_NB) } == 0 {
            return Some(SessionLock { fd });
        }
        if std::time::Instant::now() >= deadline {
            unsafe { libc::close(fd) };
            return None;
        }
        std::thread::sleep(std::time::Duration::from_millis(100));
    }
}

/// Aparelhos MTP no barramento SEM abrir sessão: só enumera o USB. Barato e seguro para repetir.
pub fn ping() -> Value {
    let _redirect = StdoutToStderr::new();
    init_once();
    let mut raw_ptr: *mut RawDevice = std::ptr::null_mut();
    let mut count: c_int = 0;
    // SAFETY: mesmo contrato de list(); nenhum aparelho é aberto
    let status = unsafe { LIBMTP_Detect_Raw_Devices(&mut raw_ptr, &mut count) };
    let mut ids = Vec::new();
    if status == LIBMTP_ERROR_NONE && !raw_ptr.is_null() && count > 0 {
        // SAFETY: `count` elementos válidos
        let raws = unsafe { std::slice::from_raw_parts(raw_ptr, count as usize) };
        for raw in raws {
            ids.push(json!({
                "id": device_id(raw.bus_location, raw.devnum),
                "vendor_id": format!("{:04x}", raw.device_entry.vendor_id),
                "product_id": format!("{:04x}", raw.device_entry.product_id),
            }));
        }
    }
    if !raw_ptr.is_null() {
        // SAFETY: vetor alocado pela libmtp com malloc
        unsafe { libc::free(raw_ptr.cast()) };
    }
    json!({ "ok": true, "devices": ids })
}

/// Limpa rótulo USB vindo do sysfs ou da tabela da libmtp (sem caracteres de controle, até 128 chars)
fn clean_usb_label(raw: &str) -> Option<String> {
    let cleaned: String = raw.chars().filter(|c| !c.is_control()).collect();
    let trimmed = cleaned.trim();
    if trimmed.is_empty() {
        None
    } else {
        Some(trimmed.chars().take(128).collect())
    }
}

/// Lê `(manufacturer, product)` por `(busnum, devnum)` direto do sysfs (`/sys/bus/usb/devices`),
/// sem abrir sessão MTP nem tocar no endpoint USB do aparelho.
fn read_sysfs_usb_names(sysfs_root: &std::path::Path) -> std::collections::HashMap<(u32, u8), (Option<String>, Option<String>)> {
    let mut map = std::collections::HashMap::new();
    let Ok(entries) = std::fs::read_dir(sysfs_root) else {
        return map;
    };
    for entry in entries.flatten() {
        let dir = entry.path();
        let Some(bus) = std::fs::read_to_string(dir.join("busnum")).ok().and_then(|s| s.trim().parse::<u32>().ok()) else {
            continue;
        };
        let Some(dev) = std::fs::read_to_string(dir.join("devnum")).ok().and_then(|s| s.trim().parse::<u8>().ok()) else {
            continue;
        };
        let maker = std::fs::read_to_string(dir.join("manufacturer")).ok().and_then(|s| clean_usb_label(&s));
        let model = std::fs::read_to_string(dir.join("product")).ok().and_then(|s| clean_usb_label(&s));
        map.insert((bus, dev), (maker, model));
    }
    map
}

/// Lista os celulares MTP ligados sem abrir sessão MTP (evita `libusb_reset_device` em segundo plano e nunca disputa `mtp.lock`).
pub fn list() -> Value {
    let _redirect = StdoutToStderr::new();
    init_once();

    let mut raw_ptr: *mut RawDevice = std::ptr::null_mut();
    let mut count: c_int = 0;
    // SAFETY: a libmtp preenche o ponteiro e a contagem sem abrir sessão nos aparelhos; o vetor é liberado ao fim
    let status = unsafe { LIBMTP_Detect_Raw_Devices(&mut raw_ptr, &mut count) };
    if status != LIBMTP_ERROR_NONE || raw_ptr.is_null() || count <= 0 {
        if !raw_ptr.is_null() {
            unsafe { libc::free(raw_ptr.cast()) };
        }
        return devices_value(&[]);
    }

    let sysfs = read_sysfs_usb_names(std::path::Path::new("/sys/bus/usb/devices"));
    let mut found = Vec::new();
    // SAFETY: `count` elementos válidos apontados por `raw_ptr`
    let raws = unsafe { std::slice::from_raw_parts(raw_ptr, count as usize) };
    for raw in raws {
        let (vid, pid) = (raw.device_entry.vendor_id, raw.device_entry.product_id);
        let loc = (raw.bus_location, raw.devnum);
        let id = device_id(loc.0, loc.1);
        let (sys_maker, sys_model) = sysfs.get(&loc).cloned().unwrap_or((None, None));
        // SAFETY: strings estáticas da tabela interna de dispositivos da libmtp (não devem ser liberadas)
        let fallback_maker = unsafe { clean_usb_label(&borrow_string(raw.device_entry.vendor)) };
        let fallback_model = unsafe { clean_usb_label(&borrow_string(raw.device_entry.product)) };
        let maker = sys_maker.or(fallback_maker);
        let model = sys_model.or(fallback_model);
        found.push((id, None, maker, model, vid, pid));
    }

    // SAFETY: vetor alocado pela própria libmtp com malloc
    unsafe { libc::free(raw_ptr.cast()) };
    devices_value(&found)
}

/// Escolhe o aparelho `id` na lista detectada. O número do dispositivo muda quando o USB é resetado:
/// sem acerto exato, segue o único aparelho do mesmo barramento (nunca adivinha entre vários).
fn pick_device(list: &[(u32, u8)], id: (u32, u8)) -> Option<usize> {
    if let Some(i) = list.iter().position(|&d| d == id) {
        return Some(i);
    }
    let same_bus: Vec<usize> = (0..list.len()).filter(|&i| list[i].0 == id.0).collect();
    if same_bus.len() == 1 { Some(same_bus[0]) } else { None }
}

/// Tentativas de abrir o aparelho quando ele está ocupado (outro programa acabou de soltá-lo)
const OPEN_ATTEMPTS: u32 = 4;

/// Abre o aparelho `id` e roda `f` nele. Libera aparelho e vetor da libmtp ao sair.
/// Se a abertura falhar, detecta de novo e tenta outra vez com espera crescente (o número do
/// dispositivo no USB pode mudar e o Android demora a liberar a sessão anterior).
pub(super) fn with_device<T>(id: (u32, u8), f: impl FnOnce(*mut MtpDevice) -> T) -> Result<T, &'static str> {
    let mut f = Some(f);
    let mut last = "device_not_found";
    for attempt in 0..OPEN_ATTEMPTS {
        if attempt > 0 {
            std::thread::sleep(std::time::Duration::from_millis(300 * attempt as u64));
        }
        let mut raw_ptr: *mut RawDevice = std::ptr::null_mut();
        let mut count: c_int = 0;
        // SAFETY: mesmo contrato de list()
        let status = unsafe { LIBMTP_Detect_Raw_Devices(&mut raw_ptr, &mut count) };
        if status != LIBMTP_ERROR_NONE || raw_ptr.is_null() || count <= 0 {
            if !raw_ptr.is_null() {
                unsafe { libc::free(raw_ptr.cast()) };
            }
            last = "device_not_found";
            continue;
        }

        // SAFETY: `count` elementos válidos apontados por `raw_ptr`
        let raws = unsafe { std::slice::from_raw_parts_mut(raw_ptr, count as usize) };
        let locs: Vec<(u32, u8)> = raws.iter().map(|r| (r.bus_location, r.devnum)).collect();
        let pick = pick_device(&locs, id);
        let outcome = match pick.map(|i| &mut raws[i]) {
            None => Err("device_not_found"),
            Some(raw) => {
                let sig = (raw.device_entry.vendor_id, raw.device_entry.product_id, raw.bus_location, raw.devnum);
                raw.device_entry.device_flags &= !DEVICE_FLAG_FORCE_RESET_ON_CLOSE;
                // SAFETY: `raw` pertence ao vetor vivo
                let dev = unsafe { LIBMTP_Open_Raw_Device_Uncached(raw) };
                if dev.is_null() {
                    Err("device_busy")
                } else {
                    let run = f.take().expect("a closure só roda uma vez");
                    let out = run(dev);
                    // SAFETY: `dev` foi aberto acima; desarma o reset USB forçado antes do Release para não derrubar o MTP no Android
                    unsafe {
                        disarm_reset_on_close_usbinfo((*dev).usbinfo, sig);
                        LIBMTP_Release_Device(dev);
                    }
                    Ok(out)
                }
            }
        };

        // SAFETY: vetor alocado pela própria libmtp com malloc; nenhum ponteiro dele é usado depois
        unsafe { libc::free(raw_ptr.cast()) };
        match outcome {
            Ok(v) => return Ok(v),
            Err(kind) => last = kind,
        }
    }
    Err(last)
}

/// Storages do aparelho: (id, descrição, capacidade, espaço livre).
/// Logo após escolher "Transferência de arquivos (MTP)", o Android pode levar algumas centenas de ms
/// para publicar o armazenamento interno na sessão; tenta uma segunda vez antes de declarar indisponível.
fn read_storages(dev: *mut MtpDevice) -> Result<Vec<(u32, String, u64, u64)>, &'static str> {
    for attempt in 0..2 {
        if attempt > 0 {
            std::thread::sleep(std::time::Duration::from_millis(250));
        }
        // SAFETY: `dev` válido dentro de with_device; sortby 0 = sem ordenação
        unsafe { LIBMTP_Clear_Errorstack(dev) };
        if unsafe { LIBMTP_Get_Storage(dev, 0) } != 0 {
            continue;
        }
        let mut out = Vec::new();
        // SAFETY: lista encadeada preenchida pela libmtp; percorrida só para leitura
        let mut cur = unsafe { (*dev).storage };
        while !cur.is_null() && out.len() < MAX_STORAGES {
            let s = unsafe { &*cur };
            let desc = unsafe { borrow_string(s.description) };
            let name = if desc.is_empty() { format!("Storage {}", s.id) } else { desc };
            out.push((s.id, name, s.max_capacity, s.free_space_bytes));
            cur = s.next;
        }
        if !out.is_empty() {
            return Ok(out);
        }
    }
    Err("storage_unavailable")
}

pub(super) type ItemRow = (u32, String, bool, u64, i64);

/// Itens de uma pasta: (id, nome, é_pasta, tamanho, modificação em segundos).
/// A libmtp devolve NULL tanto para pasta vazia quanto para erro; só a pilha de erros distingue.
/// Android falha de vez em quando ("PTP Data Expected"), então tenta de novo antes de desistir.
pub(super) fn read_items(dev: *mut MtpDevice, storage: u32, folder: u32) -> Result<Vec<ItemRow>, &'static str> {
    for attempt in 0..LIST_ATTEMPTS {
        // SAFETY: `dev` válido dentro de with_device; a lista devolvida é liberada com destroy_file_t
        unsafe { LIBMTP_Clear_Errorstack(dev) };
        let head = unsafe { LIBMTP_Get_Files_And_Folders(dev, storage, folder) };
        if head.is_null() {
            let failed = unsafe { !LIBMTP_Get_Errorstack(dev).is_null() };
            if !failed {
                return Ok(Vec::new());
            }
            if attempt + 1 < LIST_ATTEMPTS {
                std::thread::sleep(std::time::Duration::from_millis(200));
                continue;
            }
            return Err("list_failed");
        }
        let mut out = Vec::new();
        let mut cur = head;
        let mut visited = 0usize;
        while !cur.is_null() && out.len() < MAX_ITEMS && visited < MAX_ITEMS * 4 {
            visited += 1;
            let f = unsafe { &*cur };
            let name = unsafe { borrow_string(f.filename) };
            // Nome que não pode ser endereçado com segurança (barra, controle, `..`): escondido
            if !valid_folder_name(&name) {
                cur = f.next;
                continue;
            }
            out.push((f.item_id, name, f.filetype == LIBMTP_FILETYPE_FOLDER, f.filesize, f.modificationdate));
            cur = f.next;
        }
        unsafe { LIBMTP_destroy_file_t(head) };
        return Ok(out);
    }
    Err("list_failed")
}

/// Pastas primeiro, depois nome (sem diferenciar maiúsculas)
fn sorted_items(mut items: Vec<(u32, String, bool, u64, i64)>) -> Vec<Value> {
    items.sort_by(|a, b| b.2.cmp(&a.2).then_with(|| a.1.to_lowercase().cmp(&b.1.to_lowercase())));
    items
        .into_iter()
        .map(|(id, name, is_folder, size, modified)| {
            json!({ "id": id, "name": name, "is_folder": is_folder, "size": size, "modified": modified })
        })
        .collect()
}

/// Nome de pasta aceito na descida: não vazio, sem NUL e dentro do limite de nome do MTP/Android
pub(super) fn valid_folder_name(name: &str) -> bool {
    // Sem `/` (um nome com barra viraria outro caminho ao ser juntado), sem controle e sem `.`/`..`.
    // Um aparelho hostil pode listar nomes assim; eles são escondidos em vez de endereçados.
    !name.is_empty() && name.len() <= 255 && name != "." && name != ".." && !name.chars().any(|c| c == '/' || c.is_control())
}

/// Navegação somente leitura. `storage` None lista os storages; com storage lista a raiz ou, com `path`,
/// a pasta final. `path` é a sequência de NOMES de pasta a partir da raiz do storage. Os ids de objeto do
/// Android valem só dentro de uma sessão MTP (mudam a cada abertura), então a descida é refeita por nome
/// na mesma sessão. Os nomes só são comparados com o que o aparelho listou; nunca viram caminho de arquivo.
pub fn browse(device: &str, storage: Option<&str>, path: &[&str]) -> Value {
    let Some(id) = parse_device_id(device) else {
        return json!({ "ok": false, "kind": "invalid_device" });
    };
    let storage_id = match storage {
        None => None,
        Some(s) => match s.parse::<u32>() {
            Ok(v) => Some(v),
            Err(_) => return json!({ "ok": false, "kind": "invalid_storage" }),
        },
    };
    if path.len() > MAX_DEPTH || !path.iter().all(|n| valid_folder_name(n)) {
        return json!({ "ok": false, "kind": "invalid_folder" });
    }

    let _redirect = StdoutToStderr::new();
    init_once();
    let Some(_lock) = lock_session(std::time::Duration::from_secs(10)) else {
        return json!({ "ok": false, "kind": "busy" });
    };

    let outcome = with_device(id, |dev| match storage_id {
        None => read_storages(dev).map(|list| {
            json!({
                "ok": true,
                "kind": "storages",
                "items": list.into_iter().map(|(sid, name, max, free)| json!({
                    "storage_id": sid, "name": name, "capacity": max, "free": free
                })).collect::<Vec<_>>(),
            })
        }),
        Some(sid) => descend(dev, sid, path).map(|(target, items)| {
            json!({
                "ok": true,
                "kind": "folder",
                "storage_id": sid,
                "folder_id": target,
                "items": sorted_items(items),
            })
        }),
    });

    match outcome {
        Ok(Ok(value)) => value,
        Ok(Err(kind)) | Err(kind) => json!({ "ok": false, "kind": kind }),
    }
}

/// Desce a partir da raiz seguindo os nomes e devolve (id da pasta final, itens dela)
pub(super) fn descend(dev: *mut MtpDevice, storage: u32, path: &[&str]) -> Result<(u32, Vec<ItemRow>), &'static str> {
    let mut target = FOLDER_ROOT;
    for name in path {
        let items = read_items(dev, storage, target)?;
        match items.iter().find(|(_, n, is_folder, _, _)| *is_folder && n == name) {
            Some((fid, ..)) => target = *fid,
            None => return Err("path_not_found"),
        }
    }
    Ok((target, read_items(dev, storage, target)?))
}

#[cfg(test)]
mod tests {
    #[test]
    fn unsafe_device_names_are_rejected() {
        for bad in ["", ".", "..", "a/b", "/abs", "x\ny", "tab\there", "nul\0"] {
            assert!(!valid_folder_name(bad), "{bad:?} deveria ser recusado");
        }
        assert!(valid_folder_name("Pokémon - Crystal.gbc"));
        assert!(valid_folder_name(".hidden"));
        assert!(valid_folder_name("a b (1).txt"));
        assert!(!valid_folder_name(&"x".repeat(256)));
    }

    use super::*;

    #[test]
    fn device_id_is_bus_and_devnum() {
        assert_eq!(device_id(3, 6), "3:6");
    }

    #[test]
    fn parses_only_numeric_device_ids() {
        assert_eq!(parse_device_id("3:6"), Some((3, 6)));
        assert_eq!(parse_device_id("3:600"), None, "devnum acima de u8 é inválido");
        assert_eq!(parse_device_id("3:6; rm -rf"), None);
        assert_eq!(parse_device_id("-1:6"), None);
        assert_eq!(parse_device_id(":6"), None);
        assert_eq!(parse_device_id("3"), None);
    }

    #[test]
    fn empty_list_is_ok_with_no_devices() {
        let v = devices_value(&[]);
        assert_eq!(v["ok"], true);
        assert_eq!(v["devices"].as_array().map(Vec::len), Some(0));
    }

    #[test]
    fn ids_are_hex_and_missing_names_are_null() {
        let v = devices_value(&[("3:6".into(), None, Some("Google Inc".into()), None, 0x18d1, 0x4ee2)]);
        let d = &v["devices"][0];
        assert_eq!(d["vendor_id"], "18d1");
        assert_eq!(d["product_id"], "4ee2");
        assert!(d["name"].is_null());
        assert_eq!(d["manufacturer"], "Google Inc");
    }

    #[test]
    fn folders_come_first_then_name_case_insensitive() {
        let items = vec![
            (1, "b.txt".to_string(), false, 10, 0),
            (2, "Zeta".to_string(), true, 0, 0),
            (3, "alpha".to_string(), true, 0, 0),
            (4, "A.mp3".to_string(), false, 5, 0),
        ];
        let names: Vec<String> = sorted_items(items).iter().map(|v| v["name"].as_str().unwrap().to_string()).collect();
        assert_eq!(names, vec!["alpha", "Zeta", "A.mp3", "b.txt"]);
    }

    #[test]
    fn pick_device_follows_renumbered_device_only_when_unambiguous() {
        assert_eq!(pick_device(&[(3, 38)], (3, 36)), Some(0));
        assert_eq!(pick_device(&[(3, 36), (3, 40)], (3, 36)), Some(0));
        assert_eq!(pick_device(&[(3, 38), (3, 40)], (3, 36)), None);
        assert_eq!(pick_device(&[(4, 38)], (3, 36)), None);
        assert_eq!(pick_device(&[], (3, 36)), None);
    }

    #[test]
    fn browse_rejects_bad_ids_before_touching_device() {
        assert_eq!(browse("3:6x", None, &[])["kind"], "invalid_device");
        assert_eq!(browse("3:6", Some("abc"), &[])["kind"], "invalid_storage");
        assert_eq!(browse("3:6", Some("1"), &["Download", ""])["kind"], "invalid_folder");
    }

    #[test]
    fn clean_usb_label_strips_controls_and_caps_length() {
        assert_eq!(clean_usb_label("  \n\t "), None);
        assert_eq!(clean_usb_label("  Xiaomi\n\0 "), Some("Xiaomi".into()));
        let long = "A".repeat(200);
        assert_eq!(clean_usb_label(&long).as_deref().map(str::len), Some(128));
    }

    #[test]
    fn read_sysfs_usb_names_parses_devices_and_skips_interfaces() {
        let dir = std::env::temp_dir().join(format!("kappa-mtp-sysfs-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let dev = dir.join("3-1");
        let iface = dir.join("3-1:1.0");
        std::fs::create_dir_all(&dev).unwrap();
        std::fs::create_dir_all(&iface).unwrap();
        std::fs::write(dev.join("busnum"), "3\n").unwrap();
        std::fs::write(dev.join("devnum"), "12\n").unwrap();
        std::fs::write(dev.join("manufacturer"), "Xiaomi\n").unwrap();
        std::fs::write(dev.join("product"), "POCO X7 Pro\n").unwrap();

        let map = read_sysfs_usb_names(&dir);
        let _ = std::fs::remove_dir_all(&dir);
        assert_eq!(map.len(), 1);
        assert_eq!(map.get(&(3, 12)), Some(&(Some("Xiaomi".into()), Some("POCO X7 Pro".into()))));
    }

    #[cfg(target_pointer_width = "64")]
    #[test]
    fn disarm_reset_on_close_checks_device_signature_before_clearing_bit() {
        let mut fake = PtpUsb {
            _prefix: [0u8; 0x58],
            rawdevice: RawDevice {
                device_entry: DeviceEntry {
                    vendor: std::ptr::null_mut(),
                    vendor_id: 0x2717,
                    product: std::ptr::null_mut(),
                    product_id: 0xff40,
                    device_flags: 0x1800_8106,
                },
                bus_location: 3,
                devnum: 12,
            },
        };
        let ptr: *mut c_void = (&mut fake as *mut PtpUsb).cast();
        assert!(!unsafe { disarm_reset_on_close_usbinfo(ptr, (0x2717, 0xff40, 3, 99)) });
        assert_eq!(fake.rawdevice.device_entry.device_flags, 0x1800_8106);

        assert!(unsafe { disarm_reset_on_close_usbinfo(ptr, (0x2717, 0xff40, 3, 12)) });
        assert_eq!(fake.rawdevice.device_entry.device_flags, 0x0800_8106);
    }
}
