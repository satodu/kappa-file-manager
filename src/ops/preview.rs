//! Prévia rápida (Quick Look): texto até 64 KiB e primeira página de PDF via `pdftoppm`.
//! Só arquivo regular, nunca seguindo symlink (`O_NOFOLLOW`) — espelha as defesas do resto do backend.

use std::io::Read;
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt, PermissionsExt};
use std::path::PathBuf;
use std::process::{Command, Stdio};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use serde_json::{json, Value};

use super::file_ops::require_absolute;

const MAX_TEXT: usize = 64 * 1024;
const BINARY_SNIFF: usize = 8 * 1024;
const PDF_TIMEOUT: Duration = Duration::from_secs(10);

fn err(msg: impl Into<String>) -> Value {
    json!({ "ok": false, "error": msg.into() })
}

/// `$XDG_RUNTIME_DIR/kappa/preview` (RAM, 0700); nunca um caminho vindo de fora
fn preview_dir() -> std::io::Result<PathBuf> {
    let dir = super::cloud::runtime_dir()?.join("preview");
    match std::fs::symlink_metadata(&dir) {
        Ok(m) if m.file_type().is_symlink() => {
            return Err(std::io::Error::new(std::io::ErrorKind::InvalidInput, "Pasta de prévia inválida"));
        }
        Ok(_) => {}
        Err(_) => {
            std::fs::DirBuilder::new().recursive(true).mode(0o700).create(&dir)?;
        }
    }
    Ok(dir)
}

fn require_regular(path: &str) -> Result<PathBuf, Value> {
    if let Err(e) = require_absolute(path) {
        return Err(err(e.to_string()));
    }
    let p = PathBuf::from(path);
    match std::fs::symlink_metadata(&p) {
        Ok(m) if m.file_type().is_file() => Ok(p),
        Ok(_) => Err(err("Não é um arquivo comum")),
        Err(e) => Err(err(e.to_string())),
    }
}

/// `--preview-text <caminho>`: até 64 KiB de texto; NUL nos primeiros 8 KiB = binário
pub fn preview_text(path: &str) -> Value {
    let p = match require_regular(path) {
        Ok(p) => p,
        Err(v) => return v,
    };
    let mut f = match std::fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW)
        .open(&p)
    {
        Ok(f) => f,
        Err(e) => return err(e.to_string()),
    };
    let mut buf = Vec::with_capacity(MAX_TEXT + 1);
    if let Err(e) = f.by_ref().take((MAX_TEXT + 1) as u64).read_to_end(&mut buf) {
        return err(e.to_string());
    }
    let sniff = buf.len().min(BINARY_SNIFF);
    if buf[..sniff].contains(&0) {
        return json!({ "ok": false, "binary": true });
    }
    let truncated = buf.len() > MAX_TEXT;
    buf.truncate(MAX_TEXT);
    let text = String::from_utf8_lossy(&buf).into_owned();
    let lines = if text.is_empty() { 0 } else { text.lines().count() };
    json!({ "ok": true, "text": text, "truncated": truncated, "lines": lines })
}

fn random_stem() -> String {
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    format!("p{}-{:x}", std::process::id(), nanos ^ ((nanos >> 32) as u128))
}

/// `--preview-pdf <caminho>`: renderiza a 1ª página em PNG 0600 dentro da pasta privada de prévia
pub fn preview_pdf(path: &str) -> Value {
    let p = match require_regular(path) {
        Ok(p) => p,
        Err(v) => return v,
    };
    let dir = match preview_dir() {
        Ok(d) => d,
        Err(e) => return err(e.to_string()),
    };
    let stem = dir.join(random_stem());
    let mut child = match Command::new("pdftoppm")
        .args(["-png", "-r", "96", "-f", "1", "-l", "1", "-singlefile", "--"])
        .arg(&p)
        .arg(&stem)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
    {
        Ok(c) => c,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
            return json!({ "ok": false, "missing": "pdftoppm" });
        }
        Err(e) => return err(e.to_string()),
    };
    let started = Instant::now();
    let status = loop {
        match child.try_wait() {
            Ok(Some(s)) => break s,
            Ok(None) if started.elapsed() <= PDF_TIMEOUT => {
                std::thread::sleep(Duration::from_millis(50));
            }
            Ok(None) => {
                let _ = child.kill();
                let _ = child.wait();
                return err("Tempo esgotado ao gerar a prévia do PDF");
            }
            Err(e) => return err(e.to_string()),
        }
    };
    if !status.success() {
        return err("Não foi possível gerar a prévia do PDF");
    }
    let png = stem.with_extension("png");
    match std::fs::symlink_metadata(&png) {
        Ok(m) if m.file_type().is_file() => {}
        _ => return err("Não foi possível gerar a prévia do PDF"),
    }
    // pdftoppm cria com o umask comum; a prévia mora numa pasta 0700, mas o arquivo em si fica 0600
    let _ = std::fs::set_permissions(&png, std::fs::Permissions::from_mode(0o600));
    json!({ "ok": true, "image": png.to_string_lossy() })
}

/// `--preview-clean`: apaga os PNG gerados nesta sessão na pasta privada de prévia
pub fn preview_clean() -> Value {
    let dir = match preview_dir() {
        Ok(d) => d,
        Err(e) => return err(e.to_string()),
    };
    preview_clean_in(&dir)
}

fn preview_clean_in(dir: &std::path::Path) -> Value {
    let entries = match std::fs::read_dir(dir) {
        Ok(r) => r,
        Err(e) => return err(e.to_string()),
    };
    for entry in entries.flatten() {
        let p = entry.path();
        let is_png = p.extension().map(|e| e == "png").unwrap_or(false);
        if is_png
            && std::fs::symlink_metadata(&p).map(|m| m.file_type().is_file()).unwrap_or(false)
        {
            let _ = std::fs::remove_file(&p);
        }
    }
    json!({ "ok": true })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn scratch(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("kappa-preview-{}-{}", name, std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn normal_text_with_line_count() {
        let root = scratch("normal");
        let f = root.join("a.txt");
        std::fs::write(&f, "um\ndois\ntrês").unwrap();
        let v = preview_text(f.to_str().unwrap());
        assert_eq!(v["ok"], true);
        assert_eq!(v["text"], "um\ndois\ntrês");
        assert_eq!(v["truncated"], false);
        assert_eq!(v["lines"], 3);
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn truncates_at_64kib() {
        let root = scratch("truncated");
        let f = root.join("big.txt");
        std::fs::write(&f, vec![b'a'; MAX_TEXT + 5000]).unwrap();
        let v = preview_text(f.to_str().unwrap());
        assert_eq!(v["ok"], true);
        assert_eq!(v["truncated"], true);
        assert_eq!(v["text"].as_str().unwrap().len(), MAX_TEXT);
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn binary_detected_by_nul_in_first_8kib() {
        let root = scratch("binary");
        let f = root.join("b.bin");
        let mut data = vec![b'x'; 100];
        data.push(0);
        data.extend_from_slice(b"resto");
        std::fs::write(&f, &data).unwrap();
        let v = preview_text(f.to_str().unwrap());
        assert_eq!(v["ok"], false);
        assert_eq!(v["binary"], true);
        assert!(v.get("text").is_none());
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn symlink_and_directory_are_refused() {
        let root = scratch("refused");
        std::fs::write(root.join("real.txt"), "segredo").unwrap();
        std::os::unix::fs::symlink(root.join("real.txt"), root.join("link.txt")).unwrap();
        std::fs::create_dir_all(root.join("pasta")).unwrap();

        let link = preview_text(root.join("link.txt").to_str().unwrap());
        assert_eq!(link["ok"], false);
        assert!(link.get("text").is_none());

        let dir = preview_text(root.join("pasta").to_str().unwrap());
        assert_eq!(dir["ok"], false);
        assert!(dir.get("text").is_none());

        let rel = preview_text("relativo.txt");
        assert_eq!(rel["ok"], false);
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn pdf_symlink_and_dir_are_refused_without_spawning() {
        let root = scratch("pdfrefused");
        std::fs::write(root.join("real.pdf"), "%PDF-falso").unwrap();
        std::os::unix::fs::symlink(root.join("real.pdf"), root.join("link.pdf")).unwrap();
        assert_eq!(preview_pdf(root.join("link.pdf").to_str().unwrap())["ok"], false);
        assert_eq!(preview_pdf(root.to_str().unwrap())["ok"], false);
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn clean_removes_only_png_in_preview_dir() {
        let root = scratch("clean");
        let png = root.join("a.png");
        let keep = root.join("a.txt");
        std::fs::write(&png, "img").unwrap();
        std::fs::write(&keep, "fica").unwrap();
        assert_eq!(preview_clean_in(&root)["ok"], true);
        assert!(!png.exists());
        assert!(keep.exists());
        let _ = std::fs::remove_dir_all(&root);
    }
}
