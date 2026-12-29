//! Painel inicial: recentes, estatísticas de Downloads e tamanho da lixeira.
//! Só leitura do primeiro nível das pastas XDG: nomes, tamanhos e datas, na hora.
//! Não grava nada em disco, não segue links e não lê conteúdo de arquivo.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

use chrono::Local;
use serde_json::{Value, json};

use crate::core::entry::FileEntry;

const RECENT_PER_FOLDER: usize = 2_000;
const DOWNLOADS_CAP: usize = 20_000;
const RECENT_LIMIT: usize = 12;

/// Arquivos regulares do primeiro nível de `dir` (sem ocultos, sem links), até `cap` entradas lidas.
/// Pasta inexistente/sem permissão vale como vazia.
fn regular_files(dir: &Path, cap: usize) -> Vec<FileEntry> {
    let Ok(read_dir) = std::fs::read_dir(dir) else {
        return Vec::new();
    };
    let mut entries = Vec::new();
    for item in read_dir.take(cap) {
        let Ok(item) = item else { continue };
        if item.file_name().to_string_lossy().starts_with('.') {
            continue;
        }
        let path = item.path();
        let Ok(meta) = std::fs::symlink_metadata(&path) else {
            continue;
        };
        if meta.file_type().is_symlink() || !meta.is_file() {
            continue;
        }
        if let Ok(entry) = FileEntry::from_path(&path) {
            if entry.is_regular && !entry.is_symlink && !entry.is_dir {
                entries.push(entry);
            }
        }
    }
    entries
}

fn recent_from(folders: &[PathBuf]) -> Vec<Value> {
    let mut entries: Vec<FileEntry> = folders
        .iter()
        .flat_map(|f| regular_files(f, RECENT_PER_FOLDER))
        .collect();
    entries.sort_by(|a, b| {
        b.modified_timestamp
            .cmp(&a.modified_timestamp)
            .then_with(|| a.path.cmp(&b.path))
    });
    entries.truncate(RECENT_LIMIT);
    entries
        .iter()
        .map(|e| {
            json!({
                "name": e.name,
                "path": e.path.to_string_lossy(),
                "is_dir": false,
                "kind": e.kind.as_str(),
                "size_bytes": e.size_bytes,
                "size_formatted": e.size_formatted,
                "modified_timestamp": e.modified_timestamp,
                "modified_formatted": e.modified_formatted,
            })
        })
        .collect()
}

fn downloads_from(dir: Option<&Path>, start_of_today: i64) -> Value {
    let entries = dir.map_or_else(Vec::new, |d| regular_files(d, DOWNLOADS_CAP));
    let mut by_kind: BTreeMap<&'static str, (u64, u64)> = BTreeMap::new();
    let mut total_bytes = 0u64;
    let mut today = 0u64;
    for e in &entries {
        total_bytes = total_bytes.saturating_add(e.size_bytes);
        if e.modified_timestamp >= start_of_today {
            today += 1;
        }
        let slot = by_kind.entry(e.kind.as_str()).or_default();
        slot.0 += 1;
        slot.1 = slot.1.saturating_add(e.size_bytes);
    }
    json!({
        "path": dir.map(|d| d.to_string_lossy().into_owned()).unwrap_or_default(),
        "count": entries.len() as u64,
        "total_bytes": total_bytes,
        "today": today,
        "by_kind": by_kind.iter().map(|(k, (count, bytes))| {
            (k.to_string(), json!({ "count": count, "bytes": bytes }))
        }).collect::<serde_json::Map<String, Value>>(),
    })
}

/// `(count, total_bytes)`: pastas e links contam, mas só arquivo regular soma bytes.
fn trash_from(dir: &Path) -> (u64, u64) {
    let Ok(read_dir) = std::fs::read_dir(dir) else {
        return (0, 0);
    };
    let mut count = 0u64;
    let mut total_bytes = 0u64;
    for item in read_dir.flatten() {
        count += 1;
        if let Ok(meta) = std::fs::symlink_metadata(item.path()) {
            if meta.is_file() {
                total_bytes = total_bytes.saturating_add(meta.len());
            }
        }
    }
    (count, total_bytes)
}

fn start_of_today() -> i64 {
    Local::now()
        .date_naive()
        .and_hms_opt(0, 0, 0)
        .and_then(|naive| naive.and_local_timezone(Local).single())
        .map(|dt| dt.timestamp())
        .unwrap_or(0)
}

/// Monta o JSON do painel; pasta que não existe é tratada como vazia, nunca falha.
pub fn dashboard() -> Value {
    let folders: Vec<PathBuf> = [
        dirs::download_dir(),
        dirs::document_dir(),
        dirs::picture_dir(),
        dirs::desktop_dir(),
        dirs::video_dir(),
        dirs::audio_dir(),
    ]
    .into_iter()
    .flatten()
    .collect();
    let downloads = dirs::download_dir();
    let trash_dir = dirs::data_dir().map(|d| d.join("Trash").join("files"));
    let (trash_count, trash_bytes) = trash_dir
        .as_deref()
        .map(trash_from)
        .unwrap_or((0, 0));

    json!({
        "ok": true,
        "recent": recent_from(&folders),
        "downloads": downloads_from(downloads.as_deref(), start_of_today()),
        "trash": { "count": trash_count, "total_bytes": trash_bytes },
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::os::unix::{ffi::OsStrExt, fs::symlink};

    fn scratch(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("kappa-dashboard-{}-{}", name, std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn set_mtime(path: &Path, secs: i64) {
        let c = std::ffi::CString::new(path.as_os_str().as_bytes()).unwrap();
        let times = [
            libc::timespec { tv_sec: secs as _, tv_nsec: 0 },
            libc::timespec { tv_sec: secs as _, tv_nsec: 0 },
        ];
        assert_eq!(unsafe { libc::utimensat(libc::AT_FDCWD, c.as_ptr(), times.as_ptr(), 0) }, 0);
    }

    #[test]
    fn recent_sorts_limits_and_skips_hidden_symlinks_and_dirs() {
        let dir = scratch("recent");
        let base = 1_700_000_000i64;
        for i in 0..15 {
            let p = dir.join(format!("file{i:02}.txt"));
            fs::write(&p, b"x").unwrap();
            set_mtime(&p, base + i * 10);
        }
        let hidden = dir.join(".hidden.txt");
        fs::write(&hidden, b"x").unwrap();
        set_mtime(&hidden, base + 10_000);
        symlink(dir.join("file00.txt"), dir.join("link.txt")).unwrap();
        fs::create_dir(dir.join("subdir")).unwrap();

        let recent = recent_from(&[dir.clone(), dir.join("missing")]);
        assert_eq!(recent.len(), 12);
        assert_eq!(recent[0]["name"], "file14.txt");
        assert_eq!(recent[11]["name"], "file03.txt");
        assert_eq!(recent[0]["is_dir"], false);
        assert_eq!(recent[0]["kind"], "document");
        assert_eq!(recent[0]["path"], dir.join("file14.txt").to_string_lossy().into_owned());
        assert!(recent.iter().all(|r| !r["name"].as_str().unwrap().starts_with('.')));
        assert!(recent.iter().all(|r| r["name"] != "link.txt"));
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn downloads_counts_today_total_and_by_kind() {
        let dir = scratch("downloads");
        let today_start = 1_700_000_000i64;
        let yesterday = today_start - 86_400;
        for (name, bytes, mtime) in [
            ("a.png", 100usize, today_start + 10),
            ("b.mp4", 200, today_start + 20),
            ("c.txt", 50, yesterday),
            ("d.png", 10, yesterday + 5),
        ] {
            let p = dir.join(name);
            fs::write(&p, vec![b'x'; bytes]).unwrap();
            set_mtime(&p, mtime);
        }
        fs::write(dir.join(".secret.png"), b"12345").unwrap();
        symlink(dir.join("a.png"), dir.join("link.png")).unwrap();
        fs::create_dir(dir.join("folder.png")).unwrap();

        let v = downloads_from(Some(&dir), today_start);
        assert_eq!(v["count"], 4);
        assert_eq!(v["total_bytes"], 360);
        assert_eq!(v["today"], 2);
        assert_eq!(v["by_kind"]["image"]["count"], 2);
        assert_eq!(v["by_kind"]["image"]["bytes"], 110);
        assert_eq!(v["by_kind"]["video"]["count"], 1);
        assert_eq!(v["by_kind"]["video"]["bytes"], 200);
        assert_eq!(v["by_kind"]["document"]["count"], 1);
        assert_eq!(v["by_kind"]["document"]["bytes"], 50);
        assert!(v["by_kind"].get("audio").is_none());

        let missing = downloads_from(Some(&dir.join("missing")), today_start);
        assert_eq!(missing["count"], 0);
        assert_eq!(missing["total_bytes"], 0);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn trash_missing_is_zero_and_only_regular_files_sum_bytes() {
        let dir = scratch("trash");
        assert_eq!(trash_from(&dir.join("missing")), (0, 0));
        fs::write(dir.join("old.txt"), b"12345").unwrap();
        fs::create_dir(dir.join("folder")).unwrap();
        symlink(dir.join("old.txt"), dir.join("link.txt")).unwrap();
        assert_eq!(trash_from(&dir), (3, 5));
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn dashboard_shape_is_always_ok() {
        let v = dashboard();
        assert_eq!(v["ok"], true);
        assert!(v["recent"].is_array());
        assert!(v["downloads"]["by_kind"].is_object());
        assert!(v["trash"]["count"].is_number());
    }
}
