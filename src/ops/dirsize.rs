use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

use serde::Serialize;

pub const MAX_ENTRIES: u64 = 1_000_000;
pub const MAX_DURATION: Duration = Duration::from_secs(15);

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
pub struct DirSize {
    pub bytes: u64,
    pub files: u64,
    pub dirs: u64,
    pub partial: bool,
    pub skipped: u64,
}

/// Soma o tamanho recursivo de uma pasta sem seguir symlinks e sem atravessar pontos de montagem.
/// Para ao cancelar, atingir `MAX_ENTRIES` ou estourar `MAX_DURATION` (`partial = true`).
pub fn dir_size(path: &Path, cancel: &AtomicBool) -> DirSize {
    dir_size_with_limits(path, cancel, MAX_ENTRIES, MAX_DURATION)
}

pub(crate) fn dir_size_with_limits(
    path: &Path,
    cancel: &AtomicBool,
    max_entries: u64,
    max_duration: Duration,
) -> DirSize {
    let mut out = DirSize::default();
    let root_meta = match std::fs::symlink_metadata(path) {
        Ok(m) => m,
        Err(_) => {
            out.skipped = 1;
            return out;
        }
    };

    if root_meta.file_type().is_symlink() {
        return out;
    }
    if root_meta.file_type().is_file() {
        out.bytes = root_meta.len();
        out.files = 1;
        return out;
    }
    if !root_meta.file_type().is_dir() {
        return out;
    }

    let root_dev = root_meta.dev();
    let started = Instant::now();
    let mut seen: u64 = 0;
    let mut stack: Vec<PathBuf> = vec![path.to_path_buf()];

    while let Some(dir) = stack.pop() {
        if cancel.load(Ordering::Relaxed) || started.elapsed() >= max_duration {
            out.partial = true;
            break;
        }
        let entries = match std::fs::read_dir(&dir) {
            Ok(rd) => rd,
            Err(_) => {
                out.skipped += 1;
                continue;
            }
        };
        for entry in entries {
            if cancel.load(Ordering::Relaxed) || seen >= max_entries || started.elapsed() >= max_duration {
                out.partial = true;
                return out;
            }
            seen += 1;
            let entry = match entry {
                Ok(e) => e,
                Err(_) => {
                    out.skipped += 1;
                    continue;
                }
            };
            let child = entry.path();
            let meta = match std::fs::symlink_metadata(&child) {
                Ok(m) => m,
                Err(_) => {
                    out.skipped += 1;
                    continue;
                }
            };
            let ft = meta.file_type();
            if ft.is_symlink() {
                continue;
            }
            if meta.dev() != root_dev {
                // Não atravessa ponto de montagem / outro filesystem.
                continue;
            }
            if ft.is_dir() {
                out.dirs += 1;
                stack.push(child);
            } else if ft.is_file() {
                out.files += 1;
                out.bytes = out.bytes.saturating_add(meta.len());
            }
        }
    }

    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn scratch(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("kappa-dirsize-{}-{}", name, std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn sums_files_and_counts_dirs() {
        let root = scratch("sum");
        std::fs::create_dir_all(root.join("a/b")).unwrap();
        std::fs::write(root.join("one.bin"), vec![0u8; 10]).unwrap();
        std::fs::write(root.join("a/two.bin"), vec![0u8; 25]).unwrap();
        std::fs::write(root.join("a/b/three.bin"), vec![0u8; 5]).unwrap();

        let res = dir_size(&root, &AtomicBool::new(false));
        assert_eq!(res.bytes, 40);
        assert_eq!(res.files, 3);
        assert_eq!(res.dirs, 2);
        assert!(!res.partial);
        assert_eq!(res.skipped, 0);
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn does_not_follow_symlinks() {
        let root = scratch("symlink");
        let target_dir = root.join("outside");
        let scan_dir = root.join("scan");
        std::fs::create_dir_all(&target_dir).unwrap();
        std::fs::create_dir_all(&scan_dir).unwrap();
        std::fs::write(target_dir.join("big.bin"), vec![0u8; 1024]).unwrap();
        std::fs::write(scan_dir.join("real.bin"), vec![0u8; 7]).unwrap();
        std::os::unix::fs::symlink(target_dir.join("big.bin"), scan_dir.join("link_file")).unwrap();
        std::os::unix::fs::symlink(&target_dir, scan_dir.join("link_dir")).unwrap();

        let res = dir_size(&scan_dir, &AtomicBool::new(false));
        assert_eq!(res.bytes, 7);
        assert_eq!(res.files, 1);
        assert_eq!(res.dirs, 0);
        assert!(!res.partial);
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn entry_cap_and_cancel_set_partial() {
        let root = scratch("cap");
        for i in 0..5 {
            std::fs::write(root.join(format!("f{i}.txt")), "abcd").unwrap();
        }
        let capped = dir_size_with_limits(&root, &AtomicBool::new(false), 2, Duration::from_secs(15));
        assert!(capped.partial);
        assert!(capped.files <= 2);

        let cancelled = dir_size(&root, &AtomicBool::new(true));
        assert!(cancelled.partial);
        assert_eq!(cancelled.files, 0);
        let _ = std::fs::remove_dir_all(&root);
    }
}
