//! Miniaturas de vídeo (`ffmpeg`) e PDF (`pdftoppm`) para a grade.
//! Só arquivo regular (`symlink_metadata`, sem seguir links), até 4 GiB, sem shell,
//! saída em `$XDG_RUNTIME_DIR/kappa/thumbs` (RAM, 0700; arquivos 0600; teto de 512).

use std::collections::hash_map::DefaultHasher;
use std::ffi::{OsStr, OsString};
use std::hash::{Hash, Hasher};
use std::io;
use std::os::unix::fs::{DirBuilderExt, PermissionsExt};
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use serde_json::{json, Value};

use super::file_ops::require_absolute;

const MAX_THUMB_BYTES: u64 = 4 * 1024 * 1024 * 1024;
const MAX_OUTPUT_BYTES: u64 = 2 * 1024 * 1024;
const THUMB_TIMEOUT: Duration = Duration::from_secs(8);
const MAX_THUMBS: usize = 512;
const VIDEO_EXTS: &[&str] = &["mp4", "mkv", "webm", "mov", "avi", "m4v"];
const CHILD_ENV_ALLOW: &[&str] = &["PATH", "HOME", "LANG"];

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum ThumbKind {
    Video,
    Pdf,
}

fn err(msg: impl Into<String>) -> Value {
    json!({ "ok": false, "error": msg.into() })
}

fn thumb_kind_for(path: &Path) -> Option<ThumbKind> {
    let ext = path.extension()?.to_str()?.to_ascii_lowercase();
    if ext == "pdf" {
        Some(ThumbKind::Pdf)
    } else if VIDEO_EXTS.contains(&ext.as_str()) {
        Some(ThumbKind::Video)
    } else {
        None
    }
}

/// Cria/valida `<XDG_RUNTIME_DIR>/kappa/<name>` (somente RAM/tmpfs, nunca `~/.cache`).
pub(super) fn runtime_subdir(name: &str) -> io::Result<PathBuf> {
    let xdg = std::env::var_os("XDG_RUNTIME_DIR");
    runtime_subdir_from(xdg.as_deref(), name)
}

fn ensure_private_dir(dir: &Path) -> io::Result<()> {
    match std::fs::symlink_metadata(dir) {
        Ok(m) => {
            if !m.file_type().is_dir() {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidInput,
                    "Pasta de runtime inválida",
                ));
            }
            if (m.permissions().mode() & 0o777) != 0o700 {
                std::fs::set_permissions(dir, std::fs::Permissions::from_mode(0o700))?;
            }
        }
        Err(e) if e.kind() == io::ErrorKind::NotFound => {
            std::fs::DirBuilder::new().mode(0o700).create(dir)?;
        }
        Err(e) => return Err(e),
    }
    Ok(())
}

fn runtime_subdir_from(xdg: Option<&OsStr>, name: &str) -> io::Result<PathBuf> {
    let base = match xdg.filter(|v| !v.is_empty()).map(PathBuf::from) {
        Some(p) if p.is_absolute() => p,
        _ => {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "XDG_RUNTIME_DIR não definido",
            ));
        }
    };
    let kappa = base.join("kappa");
    ensure_private_dir(&kappa)?;
    let dir = kappa.join(name);
    ensure_private_dir(&dir)?;
    Ok(dir)
}

/// `$XDG_RUNTIME_DIR/kappa/thumbs` (RAM/tmpfs, 0700); recusa sem `XDG_RUNTIME_DIR`.
fn thumbs_dir() -> io::Result<PathBuf> {
    runtime_subdir("thumbs")
}

/// Rejeita qualquer symlink no próprio caminho ou em qualquer diretório ancestral.
fn has_symlink_in_path(path: &Path) -> io::Result<bool> {
    for ancestor in path.ancestors() {
        if ancestor.as_os_str().is_empty() || ancestor == Path::new("/") {
            continue;
        }
        if std::fs::symlink_metadata(ancestor)?.file_type().is_symlink() {
            return Ok(true);
        }
    }
    Ok(false)
}

fn mtime_nanos(meta: &std::fs::Metadata) -> u128 {
    meta.modified()
        .ok()
        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map(|d| d.as_nanos())
        .unwrap_or(0)
}

fn thumb_key(path: &str, size: u64, mtime: u128) -> String {
    let mut h = DefaultHasher::new();
    path.hash(&mut h);
    size.hash(&mut h);
    mtime.hash(&mut h);
    format!("{:016x}", h.finish())
}

fn check_regular_for_thumb(
    path: &str,
    max_bytes: u64,
) -> Result<(PathBuf, u64, u128, ThumbKind), Value> {
    if let Err(e) = require_absolute(path) {
        return Err(err(e.to_string()));
    }
    let p = PathBuf::from(path);
    let kind = match thumb_kind_for(&p) {
        Some(k) => k,
        None => return Err(err("Formato sem suporte a miniatura")),
    };
    match has_symlink_in_path(&p) {
        Ok(true) => return Err(err("Caminho contém link simbólico")),
        Ok(false) => {}
        Err(e) => return Err(err(e.to_string())),
    }
    let meta = match std::fs::symlink_metadata(&p) {
        Ok(m) => m,
        Err(e) => return Err(err(e.to_string())),
    };
    if !meta.file_type().is_file() {
        return Err(err("Não é um arquivo comum"));
    }
    let size = meta.len();
    if size == 0 {
        return Err(err("Arquivo vazio"));
    }
    if size > max_bytes {
        return Err(err("Arquivo grande demais para miniatura"));
    }
    Ok((p, size, mtime_nanos(&meta), kind))
}

fn ffmpeg_args(input: &Path, output: &Path, seek: &str) -> Vec<OsString> {
    vec![
        OsString::from("-nostdin"),
        OsString::from("-v"),
        OsString::from("error"),
        OsString::from("-protocol_whitelist"),
        OsString::from("file,pipe"),
        OsString::from("-max_pixels"),
        OsString::from("67108864"),
        OsString::from("-ss"),
        OsString::from(seek),
        OsString::from("-i"),
        input.as_os_str().to_os_string(),
        OsString::from("-frames:v"),
        OsString::from("1"),
        OsString::from("-vf"),
        OsString::from("scale=304:304:force_original_aspect_ratio=decrease"),
        OsString::from("-f"),
        OsString::from("image2"),
        OsString::from("-update"),
        OsString::from("1"),
        output.as_os_str().to_os_string(),
    ]
}

fn pdftoppm_args(input: &Path, output_stem: &Path) -> Vec<OsString> {
    vec![
        OsString::from("-png"),
        OsString::from("-r"),
        OsString::from("48"),
        OsString::from("-f"),
        OsString::from("1"),
        OsString::from("-l"),
        OsString::from("1"),
        OsString::from("-singlefile"),
        OsString::from("-scale-to"),
        OsString::from("304"),
        OsString::from("--"),
        input.as_os_str().to_os_string(),
        output_stem.as_os_str().to_os_string(),
    ]
}

enum RunOutcome {
    Ok,
    Failed,
    Missing,
    Timeout,
    Error(String),
}

pub(super) fn apply_safe_child_env(cmd: &mut Command) {
    cmd.env_clear();
    for var in CHILD_ENV_ALLOW {
        if let Some(val) = std::env::var_os(var) {
            cmd.env(var, val);
        }
    }
    cmd.stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    // Mata o filho se o processo pai morrer (evita ffmpeg/pdftoppm órfãos).
    unsafe {
        cmd.pre_exec(|| {
            libc::prctl(libc::PR_SET_PDEATHSIG, libc::SIGKILL);
            Ok(())
        });
    }
}

fn run_with_timeout(program: &str, args: &[OsString], timeout: Duration) -> RunOutcome {
    let mut cmd = Command::new(program);
    cmd.args(args);
    apply_safe_child_env(&mut cmd);
    let mut child = match cmd.spawn() {
        Ok(c) => c,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return RunOutcome::Missing,
        Err(e) => return RunOutcome::Error(e.to_string()),
    };

    let started = Instant::now();
    let status = loop {
        match child.try_wait() {
            Ok(Some(s)) => break s,
            Ok(None) if started.elapsed() <= timeout => {
                std::thread::sleep(Duration::from_millis(40));
            }
            Ok(None) => {
                let _ = child.kill();
                let _ = child.wait();
                return RunOutcome::Timeout;
            }
            Err(e) => return RunOutcome::Error(e.to_string()),
        }
    };
    if status.success() {
        RunOutcome::Ok
    } else {
        RunOutcome::Failed
    }
}

fn is_regular_file(path: &Path) -> bool {
    std::fs::symlink_metadata(path)
        .map(|m| m.file_type().is_file())
        .unwrap_or(false)
}

/// Mantém no máximo `max_files` arquivos `.png` na pasta, removendo os mais antigos.
fn prune_thumbs(dir: &Path, max_files: usize) {
    let entries = match std::fs::read_dir(dir) {
        Ok(r) => r,
        Err(_) => return,
    };
    let mut files: Vec<(SystemTime, PathBuf)> = Vec::new();
    for entry in entries.flatten() {
        let p = entry.path();
        if p.extension().map(|e| e == "png").unwrap_or(false) {
            if let Ok(m) = std::fs::symlink_metadata(&p) {
                if m.file_type().is_file() {
                    let t = m.modified().unwrap_or(UNIX_EPOCH);
                    files.push((t, p));
                }
            }
        }
    }
    if files.len() <= max_files {
        return;
    }
    files.sort_by_key(|(t, _)| *t);
    let remove_count = files.len() - max_files;
    for (_, p) in files.into_iter().take(remove_count) {
        let _ = std::fs::remove_file(p);
    }
}

/// `--thumb <caminho>`: gera (ou reutiliza) a miniatura PNG 0600 em `$XDG_RUNTIME_DIR/kappa/thumbs`.
pub fn thumb(path: &str) -> Value {
    let (p, size, mtime, kind) = match check_regular_for_thumb(path, MAX_THUMB_BYTES) {
        Ok(v) => v,
        Err(v) => return v,
    };
    let dir = match thumbs_dir() {
        Ok(d) => d,
        Err(e) => return err(e.to_string()),
    };

    let key = thumb_key(path, size, mtime);
    let final_png = dir.join(format!("{key}.png"));
    if is_regular_file(&final_png) {
        return json!({ "ok": true, "image": final_png.to_string_lossy() });
    }

    let tmp_stem = dir.join(format!("{key}.tmp-{}", std::process::id()));
    let tmp_png = dir.join(format!("{key}.tmp-{}.png", std::process::id()));
    let _ = std::fs::remove_file(&tmp_png);

    let outcome = match kind {
        ThumbKind::Video => {
            let first = run_with_timeout(
                "ffmpeg",
                &ffmpeg_args(&p, &tmp_png, "00:00:01"),
                THUMB_TIMEOUT,
            );
            match first {
                RunOutcome::Ok if is_regular_file(&tmp_png) => RunOutcome::Ok,
                RunOutcome::Ok | RunOutcome::Failed => {
                    let _ = std::fs::remove_file(&tmp_png);
                    run_with_timeout(
                        "ffmpeg",
                        &ffmpeg_args(&p, &tmp_png, "00:00:00"),
                        THUMB_TIMEOUT,
                    )
                }
                other => other,
            }
        }
        ThumbKind::Pdf => {
            run_with_timeout("pdftoppm", &pdftoppm_args(&p, &tmp_stem), THUMB_TIMEOUT)
        }
    };

    match outcome {
        RunOutcome::Ok => {}
        RunOutcome::Missing => {
            let _ = std::fs::remove_file(&tmp_png);
            let bin = match kind {
                ThumbKind::Video => "ffmpeg",
                ThumbKind::Pdf => "pdftoppm",
            };
            return json!({ "ok": false, "missing": bin });
        }
        RunOutcome::Timeout => {
            let _ = std::fs::remove_file(&tmp_png);
            return err("Tempo esgotado ao gerar miniatura");
        }
        RunOutcome::Failed => {
            let _ = std::fs::remove_file(&tmp_png);
            return err("Não foi possível gerar a miniatura");
        }
        RunOutcome::Error(msg) => {
            let _ = std::fs::remove_file(&tmp_png);
            return err(msg);
        }
    }

    if let Err(v) = validate_output_file(&tmp_png, MAX_OUTPUT_BYTES) {
        let _ = std::fs::remove_file(&tmp_png);
        return v;
    }

    let _ = std::fs::set_permissions(&tmp_png, std::fs::Permissions::from_mode(0o600));
    if let Err(e) = std::fs::rename(&tmp_png, &final_png) {
        let _ = std::fs::remove_file(&tmp_png);
        return err(e.to_string());
    }

    prune_thumbs(&dir, MAX_THUMBS);
    json!({ "ok": true, "image": final_png.to_string_lossy() })
}

fn validate_output_file(path: &Path, max_bytes: u64) -> Result<(), Value> {
    let meta = match std::fs::symlink_metadata(path) {
        Ok(m) => m,
        Err(_) => return Err(err("Não foi possível gerar a miniatura")),
    };
    if !meta.file_type().is_file() || meta.len() == 0 {
        return Err(err("Não foi possível gerar a miniatura"));
    }
    if meta.len() > max_bytes {
        return Err(err("Miniatura excedeu o limite de tamanho"));
    }
    Ok(())
}

/// `--thumbs-clean`: apaga os `.png` na pasta privada de miniaturas.
pub fn thumbs_clean() -> Value {
    let dir = match thumbs_dir() {
        Ok(d) => d,
        Err(e) => return err(e.to_string()),
    };
    thumbs_clean_in(&dir)
}

fn thumbs_clean_in(dir: &Path) -> Value {
    let entries = match std::fs::read_dir(dir) {
        Ok(r) => r,
        Err(e) => return err(e.to_string()),
    };
    for entry in entries.flatten() {
        let p = entry.path();
        let is_png = p.extension().map(|e| e == "png").unwrap_or(false);
        if is_png && is_regular_file(&p) {
            let _ = std::fs::remove_file(&p);
        }
    }
    json!({ "ok": true })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn scratch(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("kappa-thumbs-{}-{}", name, std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn key_is_stable_and_changes_with_mtime() {
        let a = thumb_key("/tmp/video.mp4", 1024, 100);
        let b = thumb_key("/tmp/video.mp4", 1024, 100);
        let c = thumb_key("/tmp/video.mp4", 1024, 101);
        let d = thumb_key("/tmp/video.mp4", 2048, 100);
        assert_eq!(a, b);
        assert_ne!(a, c);
        assert_ne!(a, d);
    }

    #[test]
    fn refuses_symlink_directory_relative_and_oversized() {
        let root = scratch("refused");
        let real = root.join("real.mp4");
        std::fs::write(&real, b"0123456789").unwrap();
        let link = root.join("link.mp4");
        std::os::unix::fs::symlink(&real, &link).unwrap();
        let sub = root.join("dir.pdf");
        std::fs::create_dir_all(&sub).unwrap();

        assert!(check_regular_for_thumb(link.to_str().unwrap(), MAX_THUMB_BYTES).is_err());
        assert!(check_regular_for_thumb(sub.to_str().unwrap(), MAX_THUMB_BYTES).is_err());
        assert!(check_regular_for_thumb("relativo.mp4", MAX_THUMB_BYTES).is_err());
        // Simula limite > 4 GiB usando um teto pequeno
        assert!(check_regular_for_thumb(real.to_str().unwrap(), 5).is_err());
        assert!(check_regular_for_thumb(real.to_str().unwrap(), 10).is_ok());

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn builds_expected_ffmpeg_and_pdftoppm_args() {
        let input = Path::new("/tmp/-weird.mp4");
        let out = Path::new("/run/user/1000/kappa/thumbs/abc.png");
        let ff = ffmpeg_args(input, out, "00:00:01");
        assert_eq!(
            ff,
            vec![
                "-nostdin",
                "-v",
                "error",
                "-protocol_whitelist",
                "file,pipe",
                "-max_pixels",
                "67108864",
                "-ss",
                "00:00:01",
                "-i",
                "/tmp/-weird.mp4",
                "-frames:v",
                "1",
                "-vf",
                "scale=304:304:force_original_aspect_ratio=decrease",
                "-f",
                "image2",
                "-update",
                "1",
                "/run/user/1000/kappa/thumbs/abc.png",
            ]
            .into_iter()
            .map(OsString::from)
            .collect::<Vec<_>>()
        );

        let pdf_in = Path::new("/tmp/doc.pdf");
        let stem = Path::new("/run/user/1000/kappa/thumbs/def");
        let pp = pdftoppm_args(pdf_in, stem);
        assert_eq!(
            pp,
            vec![
                "-png",
                "-r",
                "48",
                "-f",
                "1",
                "-l",
                "1",
                "-singlefile",
                "-scale-to",
                "304",
                "--",
                "/tmp/doc.pdf",
                "/run/user/1000/kappa/thumbs/def",
            ]
            .into_iter()
            .map(OsString::from)
            .collect::<Vec<_>>()
        );
    }

    #[test]
    fn prune_removes_oldest_over_limit() {
        let root = scratch("prune");
        let mut paths = Vec::new();
        for i in 0..4 {
            let p = root.join(format!("t{i}.png"));
            std::fs::write(&p, b"x").unwrap();
            std::thread::sleep(Duration::from_millis(15));
            paths.push(p);
        }
        prune_thumbs(&root, 2);
        assert!(!paths[0].exists());
        assert!(!paths[1].exists());
        assert!(paths[2].exists());
        assert!(paths[3].exists());
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn clean_removes_only_png_files() {
        let root = scratch("clean");
        let png = root.join("a.png");
        let txt = root.join("keep.txt");
        std::fs::write(&png, b"img").unwrap();
        std::fs::write(&txt, b"keep").unwrap();
        assert_eq!(thumbs_clean_in(&root)["ok"], true);
        assert!(!png.exists());
        assert!(txt.exists());
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn runtime_subdir_requires_absolute_xdg_runtime_dir_and_private_mode() {
        assert!(runtime_subdir_from(None, "thumbs").is_err());
        assert!(runtime_subdir_from(Some(OsStr::new("")), "thumbs").is_err());
        assert!(runtime_subdir_from(Some(OsStr::new("rel/path")), "thumbs").is_err());

        let root = scratch("rt");
        let dir = runtime_subdir_from(Some(root.as_os_str()), "thumbs").unwrap();
        assert_eq!(dir, root.join("kappa/thumbs"));
        assert_eq!(
            std::fs::symlink_metadata(root.join("kappa")).unwrap().permissions().mode() & 0o777,
            0o700
        );
        assert_eq!(
            std::fs::symlink_metadata(&dir).unwrap().permissions().mode() & 0o777,
            0o700
        );

        let _ = std::fs::remove_dir(&dir);
        let target = root.join("elsewhere");
        std::fs::create_dir_all(&target).unwrap();
        std::os::unix::fs::symlink(&target, &dir).unwrap();
        assert!(runtime_subdir_from(Some(root.as_os_str()), "thumbs").is_err());
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn refuses_symlink_in_ancestor_directory() {
        let root = scratch("ancestor");
        let real_dir = root.join("real");
        std::fs::create_dir_all(&real_dir).unwrap();
        std::fs::write(real_dir.join("vid.mp4"), b"12345").unwrap();
        let sym_dir = root.join("sym");
        std::os::unix::fs::symlink(&real_dir, &sym_dir).unwrap();

        let via_sym = sym_dir.join("vid.mp4");
        assert!(check_regular_for_thumb(via_sym.to_str().unwrap(), MAX_THUMB_BYTES).is_err());
        assert!(check_regular_for_thumb(real_dir.join("vid.mp4").to_str().unwrap(), MAX_THUMB_BYTES).is_ok());
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn output_size_limit_rejects_oversized_and_empty() {
        let root = scratch("outsize");
        let empty = root.join("e.png");
        let ok = root.join("ok.png");
        let big = root.join("big.png");
        std::fs::write(&empty, b"").unwrap();
        std::fs::write(&ok, b"1234").unwrap();
        std::fs::write(&big, b"123456").unwrap();

        assert!(validate_output_file(&empty, 5).is_err());
        assert!(validate_output_file(&ok, 5).is_ok());
        assert!(validate_output_file(&big, 5).is_err());
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn child_env_strips_picker_token() {
        let mut cmd = Command::new("/bin/true");
        // Garante que apenas variáveis da allowlist são copiadas após env_clear
        apply_safe_child_env(&mut cmd);
        let envs: Vec<(&OsStr, Option<&OsStr>)> = cmd.get_envs().collect();
        for (k, _) in envs {
            assert!(
                CHILD_ENV_ALLOW.iter().any(|allowed| OsStr::new(allowed) == k),
                "variável inesperada no filho: {:?}",
                k
            );
        }
    }
}
