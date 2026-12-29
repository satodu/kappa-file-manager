//! Permissões, dono, SHA-256 e atalhos (`--props-json`, `--chmod`, `--sha256`, `--symlink`).

use std::ffi::{CStr, CString};
use std::fs::File;
use std::io::{self, Read};
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd};
use std::os::unix::fs::MetadataExt;
use std::path::Path;
use std::process::{Command, Stdio};
use std::thread;
use std::time::{Duration, Instant};

use serde_json::{json, Value};

use super::file_ops::{ensure_not_protected, invalid, require_absolute, validate_file_name};

const HASH_TIMEOUT: Duration = Duration::from_secs(120);

fn wrap(result: io::Result<Value>) -> Value {
    result.unwrap_or_else(|e| json!({"ok": false, "error": e.to_string()}))
}

fn euid() -> u32 {
    unsafe { libc::geteuid() }
}

fn rwx(bits: u32) -> String {
    [(4, 'r'), (2, 'w'), (1, 'x')]
        .iter()
        .map(|&(m, c)| if bits & m != 0 { c } else { '-' })
        .collect()
}

fn user_name(uid: u32) -> Option<String> {
    let mut buf = vec![0 as libc::c_char; 4096];
    let mut pw: libc::passwd = unsafe { std::mem::zeroed() };
    let mut out: *mut libc::passwd = std::ptr::null_mut();
    let rc = unsafe { libc::getpwuid_r(uid, &mut pw, buf.as_mut_ptr(), buf.len(), &mut out) };
    if rc != 0 || out.is_null() {
        return None;
    }
    Some(unsafe { CStr::from_ptr(pw.pw_name) }.to_string_lossy().into_owned())
}

fn group_name(gid: u32) -> Option<String> {
    let mut buf = vec![0 as libc::c_char; 4096];
    let mut gr: libc::group = unsafe { std::mem::zeroed() };
    let mut out: *mut libc::group = std::ptr::null_mut();
    let rc = unsafe { libc::getgrgid_r(gid, &mut gr, buf.as_mut_ptr(), buf.len(), &mut out) };
    if rc != 0 || out.is_null() {
        return None;
    }
    Some(unsafe { CStr::from_ptr(gr.gr_name) }.to_string_lossy().into_owned())
}

fn props_inner(path: &str) -> io::Result<Value> {
    require_absolute(path)?;
    let p = Path::new(path);
    // lstat: um link é descrito por si mesmo, nunca pelo alvo
    let meta = std::fs::symlink_metadata(p)?;
    let is_symlink = meta.file_type().is_symlink();
    let link_target = if is_symlink {
        Some(std::fs::read_link(p)?.to_string_lossy().into_owned())
    } else {
        None
    };
    let mode = meta.mode() & 0o7777;
    let (uid, gid) = (meta.uid(), meta.gid());
    Ok(json!({
        "ok": true,
        "mode": format!("{:04o}", mode),
        "perms": { "owner": rwx(mode >> 6), "group": rwx(mode >> 3), "other": rwx(mode) },
        "uid": uid,
        "gid": gid,
        "owner_name": user_name(uid),
        "group_name": group_name(gid),
        "is_symlink": is_symlink,
        "link_target": link_target,
        "can_chmod": !is_symlink && uid == euid(),
    }))
}

/// Metadados sem seguir link (`--props-json <caminho>`).
pub fn props(path: &str) -> Value {
    wrap(props_inner(path))
}

fn chmod_inner(path: &str, octal: &str) -> io::Result<Value> {
    require_absolute(path)?;
    // Exatamente três dígitos octais: 000-777, sem setuid/setgid/sticky
    if octal.len() != 3 || !octal.bytes().all(|c| (b'0'..=b'7').contains(&c)) {
        return Err(invalid("Modo inválido: use três dígitos octais (000-777)"));
    }
    let mode = u32::from_str_radix(octal, 8).map_err(|_| invalid("Modo inválido"))?;
    let p = Path::new(path);
    ensure_not_protected(p)?;
    if std::fs::symlink_metadata(p)?.file_type().is_symlink() {
        return Err(invalid("Não altera permissões de link simbólico"));
    }
    let c = CString::new(path).map_err(|_| invalid("Caminho inválido"))?;
    // O_PATH|O_NOFOLLOW prende o inode sem seguir link; dono e modo valem para esse mesmo inode
    let fd = unsafe { libc::open(c.as_ptr(), libc::O_PATH | libc::O_NOFOLLOW | libc::O_CLOEXEC) };
    if fd < 0 {
        return Err(io::Error::last_os_error());
    }
    let file = File::from(unsafe { OwnedFd::from_raw_fd(fd) });
    if file.metadata()?.uid() != euid() {
        return Err(io::Error::new(io::ErrorKind::PermissionDenied, "Só o dono pode mudar as permissões"));
    }
    let proc_path = CString::new(format!("/proc/self/fd/{}", file.as_raw_fd()))
        .map_err(|_| invalid("Caminho inválido"))?;
    if unsafe { libc::chmod(proc_path.as_ptr(), mode as libc::mode_t) } != 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(json!({"ok": true, "mode": format!("{:04o}", mode)}))
}

/// Altera o modo de um arquivo ou pasta do próprio usuário (`--chmod <caminho> <octal>`).
pub fn chmod(path: &str, octal: &str) -> Value {
    wrap(chmod_inner(path, octal))
}

fn sha256_inner(path: &str) -> io::Result<Value> {
    require_absolute(path)?;
    if !std::fs::symlink_metadata(path)?.file_type().is_file() {
        return Err(invalid("SHA-256 só para arquivo regular"));
    }
    let mut child = Command::new("sha256sum")
        .arg("--")
        .arg(path)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()?;
    let deadline = Instant::now() + HASH_TIMEOUT;
    let status = loop {
        if let Some(st) = child.try_wait()? {
            break st;
        }
        if Instant::now() >= deadline {
            let _ = child.kill();
            let _ = child.wait();
            return Err(io::Error::new(io::ErrorKind::TimedOut, "Tempo esgotado ao calcular o hash"));
        }
        thread::sleep(Duration::from_millis(50));
    };
    let mut out = String::new();
    if let Some(mut stdout) = child.stdout.take() {
        stdout.read_to_string(&mut out)?;
    }
    if !status.success() {
        return Err(io::Error::other("Não foi possível calcular o hash"));
    }
    let hash = out.split_whitespace().next().unwrap_or("");
    if hash.len() != 64 || !hash.bytes().all(|c| c.is_ascii_hexdigit()) {
        return Err(io::Error::other("Saída inesperada do sha256sum"));
    }
    Ok(json!({"ok": true, "sha256": hash.to_ascii_lowercase()}))
}

/// SHA-256 de um arquivo regular via `sha256sum --` (sem shell) (`--sha256 <caminho>`).
pub fn sha256(path: &str) -> Value {
    wrap(sha256_inner(path))
}

fn create_symlink_inner(target: &str, dest_dir: &str, name: &str) -> io::Result<Value> {
    require_absolute(target)?;
    require_absolute(dest_dir)?;
    validate_file_name(name)?;
    let dir = Path::new(dest_dir);
    if !std::fs::symlink_metadata(dir)?.file_type().is_dir() {
        return Err(invalid("Destino precisa ser uma pasta"));
    }
    let link = dir.join(name);
    // symlink(2) falha com EEXIST se o nome já existe: nunca sobrescreve
    std::os::unix::fs::symlink(target, &link)?;
    Ok(json!({"ok": true, "path": link.to_string_lossy()}))
}

/// Cria um atalho absoluto `<pasta>/<nome>` apontando para `<alvo>` (`--symlink <alvo> <pasta> <nome>`).
pub fn create_symlink(target: &str, dest_dir: &str, name: &str) -> Value {
    wrap(create_symlink_inner(target, dest_dir, name))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::PermissionsExt;

    fn scratch(name: &str) -> std::path::PathBuf {
        let dir = std::env::temp_dir().join(format!("kappa-props-{}-{}", name, std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn s(p: &Path) -> String {
        p.to_string_lossy().into_owned()
    }

    fn file_with_mode(dir: &Path, name: &str, mode: u32) -> std::path::PathBuf {
        let f = dir.join(name);
        std::fs::write(&f, b"conteudo").unwrap();
        std::fs::set_permissions(&f, std::fs::Permissions::from_mode(mode)).unwrap();
        f
    }

    #[test]
    fn props_reports_mode_owner_and_symlink() {
        let dir = scratch("props");
        let f = file_with_mode(&dir, "a.txt", 0o640);
        let v = props(&s(&f));
        assert_eq!(v["ok"], true);
        assert_eq!(v["mode"], "0640");
        assert_eq!(v["perms"]["owner"], "rw-");
        assert_eq!(v["perms"]["group"], "r--");
        assert_eq!(v["perms"]["other"], "---");
        assert_eq!(v["is_symlink"], false);
        assert!(v["link_target"].is_null());
        assert_eq!(v["can_chmod"], true);

        let link = dir.join("l");
        std::os::unix::fs::symlink(&f, &link).unwrap();
        let v = props(&s(&link));
        assert_eq!(v["is_symlink"], true);
        assert_eq!(v["link_target"], s(&f));
        assert_eq!(v["can_chmod"], false);

        assert_eq!(props("relativo")["ok"], false);
        assert_eq!(props(&s(&dir.join("nao-existe")))["ok"], false);
    }

    #[test]
    fn chmod_applies_600_and_refuses_bad_modes() {
        let dir = scratch("chmod");
        let f = file_with_mode(&dir, "a.txt", 0o644);
        assert_eq!(chmod(&s(&f), "600")["ok"], true);
        assert_eq!(props(&s(&f))["mode"], "0600");
        for bad in ["4755", "2755", "1777", "abc", "8", "", "+77", "7777"] {
            assert_eq!(chmod(&s(&f), bad)["ok"], false, "aceitou {bad:?}");
        }
        assert_eq!(props(&s(&f))["mode"], "0600");
        assert_eq!(chmod("relativo", "600")["ok"], false);
    }

    #[test]
    fn chmod_refuses_symlink_and_leaves_target_alone() {
        let dir = scratch("chmod-link");
        let f = file_with_mode(&dir, "a.txt", 0o644);
        let link = dir.join("l");
        std::os::unix::fs::symlink(&f, &link).unwrap();
        assert_eq!(chmod(&s(&link), "600")["ok"], false);
        assert_eq!(props(&s(&f))["mode"], "0644");
    }

    #[test]
    fn create_symlink_never_overwrites_and_validates_name() {
        let dir = scratch("link");
        let target = file_with_mode(&dir, "alvo.txt", 0o644);
        let r = create_symlink(&s(&target), &s(&dir), "atalho");
        assert_eq!(r["ok"], true);
        assert_eq!(std::fs::read_link(dir.join("atalho")).unwrap(), target);
        assert_eq!(create_symlink(&s(&target), &s(&dir), "atalho")["ok"], false);

        std::fs::write(dir.join("arquivo"), b"guardado").unwrap();
        assert_eq!(create_symlink(&s(&target), &s(&dir), "arquivo")["ok"], false);
        assert_eq!(std::fs::read(dir.join("arquivo")).unwrap(), b"guardado");

        for bad in ["", ".", "..", "a/b", "x\0"] {
            assert_eq!(create_symlink(&s(&target), &s(&dir), bad)["ok"], false, "aceitou {bad:?}");
        }
        assert_eq!(create_symlink("relativo", &s(&dir), "novo")["ok"], false);
        assert_eq!(create_symlink(&s(&target), "relativa", "novo")["ok"], false);
        assert!(std::fs::symlink_metadata(dir.join("novo")).is_err());
    }

    #[test]
    fn sha256_matches_known_digest_and_rejects_non_regular() {
        let dir = scratch("sha");
        let f = dir.join("abc.txt");
        std::fs::write(&f, b"abc").unwrap();
        let v = sha256(&s(&f));
        assert_eq!(v["ok"], true);
        assert_eq!(v["sha256"], "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
        assert_eq!(sha256(&s(&dir))["ok"], false);
        assert_eq!(sha256("relativo")["ok"], false);
    }
}
