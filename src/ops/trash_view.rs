use std::path::{Path, PathBuf};
use std::time::UNIX_EPOCH;

use serde_json::json;

use crate::core::entry::{format_date, format_file_size, FileKind};
use super::file_ops::{invalid, require_absolute};

const MAX_ITEMS: usize = 5000;

/// Registro puro de um item da lixeira (sem tocar no disco), para testar a seleção.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TrashRecord {
    pub id: String,
    pub name: String,
    pub original_path: PathBuf,
    pub deleted_timestamp: i64,
    pub is_dir: bool,
}

/// Um id válido é só um nome de arquivo `.trashinfo` (sem `/`, sem começando com `-`):
/// nunca um caminho livre. A existência real só vale contra a listagem atual.
pub fn validate_trash_id(id: &str) -> std::io::Result<()> {
    let b = id.as_bytes();
    let ok = !b.is_empty()
        && b.len() <= 255
        && !id.starts_with('-')
        && id != "."
        && id != ".."
        && b.iter().all(|&c| c != b'/' && c != b'\\' && c != 0 && c >= 0x20 && c != 0x7f);
    if ok { Ok(()) } else { Err(invalid("Id de lixeira inválido")) }
}

/// Id estável: o nome do `.trashinfo` (ex.: `foto.png.trashinfo`).
fn record_of(item: &trash::TrashItem) -> TrashRecord {
    let id = Path::new(&item.id)
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_else(|| item.id.to_string_lossy().into_owned());
    TrashRecord {
        id,
        name: item.name.to_string_lossy().into_owned(),
        original_path: item.original_path(),
        deleted_timestamp: item.time_deleted,
        is_dir: false,
    }
}

/// Resolve ids pedidos contra os registros atuais. Id desconhecido é descartado
/// (não vira caminho); duplicados na seleção contam uma vez só.
pub fn select_by_ids<'a>(records: &'a [TrashRecord], ids: &[String]) -> Vec<&'a TrashRecord> {
    let mut out: Vec<&TrashRecord> = Vec::new();
    for id in ids {
        if validate_trash_id(id).is_err() { continue; }
        if let Some(r) = records.iter().find(|r| &r.id == id) {
            if !out.iter().any(|o| o.id == r.id) { out.push(r); }
        }
    }
    out
}

/// O mais recente com aquele caminho original apagado em ou depois de `since`.
pub fn pick_latest<'a>(records: &'a [TrashRecord], original: &Path, since: i64) -> Option<&'a TrashRecord> {
    records
        .iter()
        .filter(|r| r.original_path == original && r.deleted_timestamp >= since)
        .max_by_key(|r| r.deleted_timestamp)
}

/// A pasta pai pode ser recriada só dentro da home (nada de criar árvore fora dela).
pub fn parent_recreatable(parent: &Path, home: &Path) -> bool {
    parent == home || parent.starts_with(home)
}

/// Resultado de planejar um restore: o que pode ir, e os ids que conflitam
/// (o caminho original já existe, ou dois itens disputam o mesmo destino).
pub fn plan_restore(records: &[TrashRecord], ids: &[String], exists: impl Fn(&Path) -> bool) -> (Vec<String>, Vec<String>) {
    let mut ok: Vec<String> = Vec::new();
    let mut conflicts: Vec<String> = Vec::new();
    let mut claimed: Vec<PathBuf> = Vec::new();
    for r in select_by_ids(records, ids) {
        if exists(&r.original_path) || claimed.contains(&r.original_path) {
            conflicts.push(r.id.clone());
        } else {
            claimed.push(r.original_path.clone());
            ok.push(r.id.clone());
        }
    }
    (ok, conflicts)
}

fn list_items() -> Result<Vec<trash::TrashItem>, trash::Error> {
    let mut items = trash::os_limited::list()?;
    items.sort_by_key(|i| std::cmp::Reverse(i.time_deleted));
    items.truncate(MAX_ITEMS);
    Ok(items)
}

fn is_dir_of(item: &trash::TrashItem) -> bool {
    // A carga útil fica em `<lixeira>/files/<nome>`; sem ela, o metadata decide.
    let payload = Path::new(&item.id).parent().and_then(|p| p.parent()).map(|root| {
        root.join("files").join(&item.name)
    });
    if let Some(p) = payload {
        if let Ok(m) = std::fs::symlink_metadata(&p) { return m.is_dir(); }
    }
    matches!(trash::os_limited::metadata(item).map(|m| m.size), Ok(trash::TrashItemSize::Entries(_)))
}

pub fn list_json() -> String {
    match list_items() {
        Ok(items) => {
            let out: Vec<_> = items.iter().map(|item| {
                let is_dir = is_dir_of(item);
                let size_bytes = trash::os_limited::metadata(item).ok()
                    .and_then(|m| m.size.size()).unwrap_or(0);
                let when = UNIX_EPOCH + std::time::Duration::from_secs(item.time_deleted.max(0) as u64);
                let kind = FileKind::from_mime_and_path("", &item.original_path(), is_dir);
                json!({
                    "id": record_of(item).id,
                    "name": item.name.to_string_lossy(),
                    "original_path": item.original_path().to_string_lossy(),
                    "deleted_timestamp": item.time_deleted,
                    "deleted_formatted": format_date(when),
                    "size_bytes": size_bytes,
                    "size_formatted": if is_dir { "—".to_string() } else { format_file_size(size_bytes) },
                    "is_dir": is_dir,
                    "kind": kind.as_str(),
                })
            }).collect();
            json!({ "ok": true, "items": out }).to_string()
        }
        Err(e) => json!({ "ok": false, "error": e.to_string(), "items": [] }).to_string(),
    }
}

/// Recria a pasta pai que faltar, só dentro da home; fora dela, o restore falha visível.
fn ensure_parent(item: &trash::TrashItem) -> std::io::Result<()> {
    let parent = item.original_path();
    let Some(parent) = parent.parent() else { return Err(invalid("Caminho original sem pasta")); };
    if parent.is_dir() { return Ok(()); }
    let home = dirs::home_dir().ok_or_else(|| invalid("Sem home para recriar a pasta"))?;
    if !parent_recreatable(parent, &home) {
        return Err(invalid("A pasta original não existe mais e fica fora da home; restauração recusada"));
    }
    std::fs::create_dir_all(parent)
}

fn restore_one(item: &trash::TrashItem) -> Result<(), String> {
    ensure_parent(item).map_err(|e| e.to_string())?;
    trash::os_limited::restore_all([item.clone()]).map_err(|e| e.to_string())
}

/// Restaura os ids pedidos; quem conflita é recusado sem sobrescrever nada,
/// os demais restauram. Devolve o JSON final.
pub fn restore(ids: &[String]) -> String {
    let items = match list_items() {
        Ok(v) => v,
        Err(e) => return json!({ "ok": false, "error": e.to_string() }).to_string(),
    };
    let records: Vec<TrashRecord> = items.iter().map(record_of).collect();
    let (ok_ids, conflicts) = plan_restore(&records, ids, |p| std::fs::symlink_metadata(p).is_ok());
    let mut restored: Vec<String> = Vec::new();
    let mut errors: Vec<String> = Vec::new();
    for item in items.iter().filter(|i| ok_ids.contains(&record_of(i).id)) {
        match restore_one(item) {
            Ok(()) => restored.push(record_of(item).id),
            Err(e) => errors.push(e),
        }
    }
    let ok = conflicts.is_empty() && errors.is_empty() && !ok_ids.is_empty();
    json!({
        "ok": ok,
        "restored": restored,
        "conflicts": conflicts,
        "error": if errors.is_empty() { serde_json::Value::Null } else { json!(errors.join("; ")) },
    }).to_string()
}

/// Restaura o item mais recente com aquele original apagado em ou depois de `since` (o Desfazer).
pub fn restore_latest(original: &str, since: i64) -> String {
    if let Err(e) = require_absolute(original) {
        return json!({ "ok": false, "error": e.to_string() }).to_string();
    }
    let items = match list_items() {
        Ok(v) => v,
        Err(e) => return json!({ "ok": false, "error": e.to_string() }).to_string(),
    };
    let records: Vec<TrashRecord> = items.iter().map(record_of).collect();
    let Some(rec) = pick_latest(&records, Path::new(original), since) else {
        return json!({ "ok": false, "error": "Nada mais recente na lixeira para esse caminho" }).to_string();
    };
    let id = rec.id.clone();
    if std::fs::symlink_metadata(&rec.original_path).is_ok() {
        return json!({ "ok": false, "conflicts": [id] }).to_string();
    }
    let Some(item) = items.iter().find(|i| record_of(i).id == id) else {
        return json!({ "ok": false, "error": "Item sumiu da lixeira" }).to_string();
    };
    match restore_one(item) {
        Ok(()) => json!({ "ok": true, "restored": [id] }).to_string(),
        Err(e) => json!({ "ok": false, "error": e }).to_string(),
    }
}

pub fn purge(ids: &[String]) -> String {
    let items = match list_items() {
        Ok(v) => v,
        Err(e) => return json!({ "ok": false, "error": e.to_string() }).to_string(),
    };
    let records: Vec<TrashRecord> = items.iter().map(record_of).collect();
    let wanted = select_by_ids(&records, ids);
    let chosen: Vec<trash::TrashItem> = items.into_iter()
        .filter(|i| wanted.iter().any(|r| r.id == record_of(i).id)).collect();
    match trash::os_limited::purge_all(&chosen) {
        Ok(()) => json!({ "ok": true, "purged": chosen.len() }).to_string(),
        Err(e) => json!({ "ok": false, "error": e.to_string() }).to_string(),
    }
}

pub fn empty() -> String {
    // Esvaziar não respeita o teto da listagem: vale a lixeira inteira.
    let all = trash::os_limited::list().map(|mut v| {
        v.sort_by_key(|i| std::cmp::Reverse(i.time_deleted));
        v
    });
    match all {
        Ok(items) => {
            let n = items.len();
            match trash::os_limited::purge_all(&items) {
                Ok(()) => json!({ "ok": true, "purged": n }).to_string(),
                Err(e) => json!({ "ok": false, "error": e.to_string() }).to_string(),
            }
        }
        Err(e) => json!({ "ok": false, "error": e.to_string() }).to_string(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn rec(id: &str, original: &str, ts: i64) -> TrashRecord {
        TrashRecord {
            id: id.to_string(),
            name: Path::new(original).file_name().unwrap().to_string_lossy().into_owned(),
            original_path: PathBuf::from(original),
            deleted_timestamp: ts,
            is_dir: false,
        }
    }

    #[test]
    fn ids_are_plain_trashinfo_names_only() {
        for bad in ["", ".", "..", "../x.trashinfo", "/home/u/.local/share/Trash/info/x.trashinfo", "a/b", "-rf", "a\\b", "tab\tname"] {
            assert!(validate_trash_id(bad).is_err(), "deveria rejeitar {bad:?}");
        }
        for ok in ["foto.png.trashinfo", "Nova pasta.trashinfo", "a (1).txt.trashinfo"] {
            assert!(validate_trash_id(ok).is_ok(), "deveria aceitar {ok:?}");
        }
    }

    #[test]
    fn selection_only_matches_current_listing_and_dedupes() {
        let records = vec![rec("a.trashinfo", "/home/u/a.txt", 10), rec("b.trashinfo", "/home/u/b.txt", 20)];
        let got = select_by_ids(&records, &["b.trashinfo".into(), "b.trashinfo".into(), "sumiu.trashinfo".into(), "/etc/passwd".into()]);
        assert_eq!(got.len(), 1);
        assert_eq!(got[0].id, "b.trashinfo");
    }

    #[test]
    fn restore_plan_conflicts_on_existing_and_on_twins() {
        let records = vec![
            rec("a.trashinfo", "/home/u/a.txt", 10),
            rec("b.trashinfo", "/home/u/b.txt", 20),
            rec("c.trashinfo", "/home/u/b.txt", 30),
        ];
        let (ok, conflicts) = plan_restore(&records, &["a.trashinfo".into(), "b.trashinfo".into(), "c.trashinfo".into()],
            |p| p == Path::new("/home/u/a.txt"));
        assert_eq!(ok, vec!["b.trashinfo".to_string()]);
        assert_eq!(conflicts, vec!["a.trashinfo".to_string(), "c.trashinfo".to_string()]);
    }

    #[test]
    fn latest_picks_newest_at_or_after_since() {
        let records = vec![
            rec("velho.trashinfo", "/home/u/a.txt", 100),
            rec("novo.trashinfo", "/home/u/a.txt", 300),
            rec("meio.trashinfo", "/home/u/a.txt", 200),
            rec("outro.trashinfo", "/home/u/b.txt", 999),
        ];
        assert_eq!(pick_latest(&records, Path::new("/home/u/a.txt"), 0).unwrap().id, "novo.trashinfo");
        assert_eq!(pick_latest(&records, Path::new("/home/u/a.txt"), 200).unwrap().id, "novo.trashinfo");
        assert!(pick_latest(&records, Path::new("/home/u/a.txt"), 301).is_none());
        assert!(pick_latest(&records, Path::new("/home/u/z.txt"), 0).is_none());
    }

    #[test]
    fn parent_recreation_stays_inside_home() {
        let home = Path::new("/home/u");
        assert!(parent_recreatable(Path::new("/home/u"), home));
        assert!(parent_recreatable(Path::new("/home/u/a/b"), home));
        assert!(!parent_recreatable(Path::new("/home/u2"), home));
        assert!(!parent_recreatable(Path::new("/etc"), home));
        assert!(!parent_recreatable(Path::new("/"), home));
    }

    #[test]
    fn list_restaurar_e_purgar_na_lixeira_real_isolada() {
        // XDG_DATA_HOME temporário: o crate trash respeita essa variável no Linux.
        let root = std::env::temp_dir().join(format!("kappa-trashview-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let data = root.join("data");
        let home = root.join("home");
        std::fs::create_dir_all(&home).unwrap();
        let prev = std::env::var_os("XDG_DATA_HOME");
        unsafe { std::env::set_var("XDG_DATA_HOME", &data) };
        let cleanup = |prev: Option<std::ffi::OsString>| {
            match prev { Some(v) => unsafe { std::env::set_var("XDG_DATA_HOME", v) }, None => unsafe { std::env::remove_var("XDG_DATA_HOME") } }
            let _ = std::fs::remove_dir_all(&root);
        };

        // Arquivo dentro da "home" falsa morre na lixeira isolada (rename no mesmo volume via /tmp? não:
        // o crate usa a lixeira da home quando o topdir é o mesmo; /tmp pode ter outro topdir).
        // Se o volume de /tmp não for o da lixeira, o teste só valida o que der para observar.
        let f = home.join("nota-trashview.txt");
        std::fs::write(&f, "conteudo").unwrap();
        if trash::delete(&f).is_err() { cleanup(prev); return; }

        let listed: serde_json::Value = serde_json::from_str(&list_json()).unwrap();
        assert_eq!(listed["ok"], json!(true));
        let items = listed["items"].as_array().unwrap();
        let mine: Vec<&serde_json::Value> = items.iter().filter(|i| i["name"] == "nota-trashview.txt").collect();
        if mine.is_empty() { cleanup(prev); return; }
        let id = mine[0]["id"].as_str().unwrap().to_string();
        assert!(id.ends_with(".trashinfo"));
        assert_eq!(mine[0]["original_path"].as_str().unwrap(), f.to_string_lossy());
        assert_eq!(mine[0]["size_bytes"], json!(8));
        assert!(mine[0]["deleted_timestamp"].as_i64().unwrap() > 0);

        // Conflito: destino ocupado de novo -> recusa sem sobrescrever.
        std::fs::write(&f, "ocupante").unwrap();
        let refused: serde_json::Value = serde_json::from_str(&restore(&[id.clone()])).unwrap();
        assert_eq!(refused["ok"], json!(false));
        assert_eq!(refused["conflicts"][0].as_str().unwrap(), id);
        assert_eq!(std::fs::read_to_string(&f).unwrap(), "ocupante");

        // restore-latest também respeita o conflito.
        let since = mine[0]["deleted_timestamp"].as_i64().unwrap();
        let refused2: serde_json::Value = serde_json::from_str(&restore_latest(&f.to_string_lossy(), since)).unwrap();
        assert_eq!(refused2["ok"], json!(false));

        // Liberou: restaura o conteúdo certo.
        std::fs::remove_file(&f).unwrap();
        let restored: serde_json::Value = serde_json::from_str(&restore(&[id.clone()])).unwrap();
        assert_eq!(restored["ok"], json!(true), "{restored}");
        assert_eq!(std::fs::read_to_string(&f).unwrap(), "conteudo");

        // Purga: joga de novo e apaga de vez pelo backend.
        trash::delete(&f).unwrap();
        let gone: serde_json::Value = serde_json::from_str(&purge(&[id])).unwrap();
        assert_eq!(gone["ok"], json!(true), "{gone}");
        assert!(!f.exists());
        cleanup(prev);
    }
}
