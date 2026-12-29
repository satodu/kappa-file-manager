use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};

use serde::Deserialize;
use serde_json::{Value, json};

use super::file_ops::{self, require_absolute, validate_file_name};

pub const MAX_BATCH_ITEMS: usize = 10_000;
const REGEX_SIZE_LIMIT: usize = 1 << 20;

#[derive(Debug, Clone, Deserialize)]
#[serde(default)]
pub struct BatchRenameSpec {
    pub mode: String,
    pub find: String,
    pub replace: String,
    pub regex: bool,
    pub pattern: String,
    pub start: i64,
    pub case: String,
    pub ext: String,
}

impl Default for BatchRenameSpec {
    fn default() -> Self {
        Self {
            mode: "replace".to_string(),
            find: String::new(),
            replace: String::new(),
            regex: false,
            pattern: String::new(),
            start: 1,
            case: "lower".to_string(),
            ext: String::new(),
        }
    }
}

#[derive(Debug, Clone, Deserialize)]
pub struct RenamePair {
    pub from: String,
    pub to_name: String,
}

fn split_stem_ext(name: &str) -> (&str, Option<&str>) {
    match name.rfind('.') {
        Some(dot) if dot > 0 => (&name[..dot], Some(&name[dot + 1..])),
        _ => (name, None),
    }
}

fn title_case(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut start_word = true;
    for c in s.chars() {
        if c.is_alphanumeric() {
            if start_word {
                for up in c.to_uppercase() {
                    out.push(up);
                }
                start_word = false;
            } else {
                for lo in c.to_lowercase() {
                    out.push(lo);
                }
            }
        } else {
            out.push(c);
            start_word = true;
        }
    }
    out
}

fn apply_number_pattern(pattern: &str, stem: &str, number: i64) -> String {
    let mut out = String::with_capacity(pattern.len() + stem.len() + 8);
    let chars: Vec<char> = pattern.chars().collect();
    let mut i = 0;
    while i < chars.len() {
        if i + 6 <= chars.len()
            && chars[i] == '{'
            && chars[i + 1] == 'n'
            && chars[i + 2] == 'a'
            && chars[i + 3] == 'm'
            && chars[i + 4] == 'e'
            && chars[i + 5] == '}'
        {
            out.push_str(stem);
            i += 6;
            continue;
        }
        if chars[i] == '#' {
            let mut width = 0;
            while i < chars.len() && chars[i] == '#' {
                width += 1;
                i += 1;
            }
            out.push_str(&format!("{number:0width$}"));
            continue;
        }
        out.push(chars[i]);
        i += 1;
    }
    out
}

enum CompiledSpec<'a> {
    ReplaceLiteral(&'a str, &'a str),
    ReplaceRegex(regex::Regex, &'a str),
    Number(&'a str, i64),
    Case(&'a str),
    Ext(String),
}

impl<'a> CompiledSpec<'a> {
    fn compile(spec: &'a BatchRenameSpec) -> Result<Self, String> {
        match spec.mode.as_str() {
            "replace" => {
                if spec.regex && !spec.find.is_empty() {
                    let re = regex::RegexBuilder::new(&spec.find)
                        .size_limit(REGEX_SIZE_LIMIT)
                        .build()
                        .map_err(|_| "Expressão regular inválida".to_string())?;
                    Ok(Self::ReplaceRegex(re, &spec.replace))
                } else {
                    Ok(Self::ReplaceLiteral(&spec.find, &spec.replace))
                }
            }
            "number" => Ok(Self::Number(&spec.pattern, spec.start)),
            "case" => match spec.case.as_str() {
                "lower" | "upper" | "title" => Ok(Self::Case(&spec.case)),
                _ => Err("Modo de maiúsculas/minúsculas inválido".to_string()),
            },
            "ext" => Ok(Self::Ext(spec.ext.trim().trim_start_matches('.').to_string())),
            _ => Err("Modo de renomeação inválido".to_string()),
        }
    }

    fn transform(&self, orig_name: &str, index: usize) -> String {
        match self {
            Self::ReplaceLiteral(find, replace) => {
                if find.is_empty() {
                    orig_name.to_string()
                } else {
                    orig_name.replace(find, replace)
                }
            }
            Self::ReplaceRegex(re, replace) => re.replace_all(orig_name, *replace).into_owned(),
            Self::Number(pattern, start) => {
                let (stem, ext) = split_stem_ext(orig_name);
                let num = start.saturating_add(index as i64);
                let base = apply_number_pattern(pattern, stem, num);
                match ext {
                    Some(e) => format!("{base}.{e}"),
                    None => base,
                }
            }
            Self::Case(kind) => match *kind {
                "lower" => orig_name.to_lowercase(),
                "upper" => orig_name.to_uppercase(),
                "title" => {
                    let (stem, ext) = split_stem_ext(orig_name);
                    let titled = title_case(stem);
                    match ext {
                        Some(e) => format!("{titled}.{}", e.to_lowercase()),
                        None => titled,
                    }
                }
                _ => orig_name.to_string(),
            },
            Self::Ext(new_ext) => {
                let (stem, _) = split_stem_ext(orig_name);
                if new_ext.is_empty() {
                    stem.to_string()
                } else {
                    format!("{stem}.{new_ext}")
                }
            }
        }
    }
}

fn validate_same_parent(paths: &[String]) -> Result<PathBuf, String> {
    let mut parent: Option<PathBuf> = None;
    let mut seen: HashSet<&str> = HashSet::with_capacity(paths.len());

    for raw in paths {
        require_absolute(raw).map_err(|e| e.to_string())?;
        if !seen.insert(raw.as_str()) {
            return Err("Caminho repetido no lote".to_string());
        }
        let p = Path::new(raw);
        let Some(name) = p.file_name().and_then(|n| n.to_str()) else {
            return Err("Caminho inválido".to_string());
        };
        if name.is_empty() {
            return Err("Caminho inválido".to_string());
        }
        let Some(dir) = p.parent() else {
            return Err("Caminho inválido".to_string());
        };
        match &parent {
            None => parent = Some(dir.to_path_buf()),
            Some(first) if first != dir => {
                return Err("Todos os itens precisam estar na mesma pasta".to_string());
            }
            _ => {}
        }
    }

    parent.ok_or_else(|| "Nenhum caminho informado".to_string())
}

fn read_dir_names(dir: &Path) -> Result<HashSet<String>, String> {
    let rd = std::fs::read_dir(dir).map_err(|e| format!("Erro ao ler pasta: {e}"))?;
    let mut names = HashSet::new();
    for entry in rd.flatten() {
        names.insert(entry.file_name().to_string_lossy().into_owned());
    }
    Ok(names)
}

/// Gera a prévia do renomeio em lote sem tocar no disco.
pub fn plan(spec_json: &str, paths: &[String]) -> Value {
    if paths.is_empty() {
        return json!({ "ok": true, "items": [] });
    }
    if paths.len() > MAX_BATCH_ITEMS {
        return json!({ "ok": false, "error": format!("Limite máximo de {} itens por lote", MAX_BATCH_ITEMS) });
    }

    let spec: BatchRenameSpec = match serde_json::from_str(spec_json) {
        Ok(s) => s,
        Err(_) => return json!({ "ok": false, "error": "Especificação de renomeação inválida" }),
    };
    let compiled = match CompiledSpec::compile(&spec) {
        Ok(c) => c,
        Err(e) => return json!({ "ok": false, "error": e }),
    };
    let parent = match validate_same_parent(paths) {
        Ok(p) => p,
        Err(e) => return json!({ "ok": false, "error": e }),
    };
    let existing = match read_dir_names(&parent) {
        Ok(e) => e,
        Err(e) => return json!({ "ok": false, "error": e }),
    };

    let mut batch_sources: HashSet<String> = HashSet::with_capacity(paths.len());
    let mut planned: Vec<(String, String, String, &str)> = Vec::with_capacity(paths.len());
    let mut target_counts: HashMap<String, usize> = HashMap::with_capacity(paths.len());

    for (idx, raw) in paths.iter().enumerate() {
        let orig_name = Path::new(raw)
            .file_name()
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_default();
        batch_sources.insert(orig_name.clone());
        let to_name = compiled.transform(&orig_name, idx);
        let status = if validate_file_name(&to_name).is_err() {
            "invalid"
        } else {
            *target_counts.entry(to_name.clone()).or_insert(0) += 1;
            if to_name == orig_name { "same" } else { "ok" }
        };
        planned.push((raw.clone(), orig_name, to_name, status));
    }

    let items: Vec<Value> = planned
        .into_iter()
        .map(|(from, _orig, to_name, mut status)| {
            if status != "invalid" {
                if target_counts.get(&to_name).copied().unwrap_or(0) > 1 {
                    status = "duplicate";
                } else if status == "ok" && existing.contains(&to_name) && !batch_sources.contains(&to_name) {
                    status = "exists";
                }
            }
            json!({
                "from": from,
                "to_name": to_name,
                "status": status
            })
        })
        .collect();

    json!({ "ok": true, "items": items })
}

fn next_temp_path(parent: &Path, existing: &HashSet<String>, used: &mut HashSet<String>, counter: &mut u64) -> PathBuf {
    loop {
        let candidate = format!(".kappa-rename-{}", *counter);
        *counter += 1;
        if !existing.contains(&candidate) && used.insert(candidate.clone()) {
            return parent.join(candidate);
        }
    }
}

fn execute_two_phase<F>(
    ops: &[(PathBuf, PathBuf)],
    parent: &Path,
    existing: &HashSet<String>,
    rename_fn: F,
) -> Result<Vec<(PathBuf, PathBuf)>, String>
where
    F: Fn(&Path, &Path) -> std::io::Result<()>,
{
    let mut used_temps = HashSet::with_capacity(ops.len());
    let mut counter: u64 = 0;
    let mut staged: Vec<(PathBuf, PathBuf, PathBuf)> = Vec::with_capacity(ops.len());

    // Fase 1: todos os itens que vão mudar passam para nomes temporários únicos na mesma pasta
    for (from, to) in ops {
        let tmp = next_temp_path(parent, existing, &mut used_temps, &mut counter);
        if let Err(e) = rename_fn(from, &tmp) {
            for (orig, staged_tmp, _) in staged.iter().rev() {
                let _ = rename_fn(staged_tmp, orig);
            }
            return Err(format!("Falha ao preparar renomeação: {e}"));
        }
        staged.push((from.clone(), tmp, to.clone()));
    }

    // Fase 2: nomes temporários para os nomes finais
    let mut completed_count = 0usize;
    for (_, tmp, to) in &staged {
        if let Err(e) = rename_fn(tmp, to) {
            for (_, staged_tmp, final_to) in staged[..completed_count].iter().rev() {
                let _ = rename_fn(final_to, staged_tmp);
            }
            for (orig, staged_tmp, _) in staged.iter().rev() {
                let _ = rename_fn(staged_tmp, orig);
            }
            return Err(format!("Falha ao concluir renomeação: {e}"));
        }
        completed_count += 1;
    }

    Ok(staged.into_iter().map(|(from, _, to)| (from, to)).collect())
}

/// Aplica os pares `{from, to_name}` validando tudo novamente e usando duas fases com rollback.
pub fn apply(pairs_json: &str) -> Value {
    let pairs: Vec<RenamePair> = match serde_json::from_str(pairs_json) {
        Ok(p) => p,
        Err(_) => return json!({ "ok": false, "error": "Lista de renomeação inválida" }),
    };
    if pairs.is_empty() {
        return json!({ "ok": true, "renamed": [] });
    }
    if pairs.len() > MAX_BATCH_ITEMS {
        return json!({ "ok": false, "error": format!("Limite máximo de {} itens por lote", MAX_BATCH_ITEMS) });
    }

    let paths: Vec<String> = pairs.iter().map(|p| p.from.clone()).collect();
    let parent = match validate_same_parent(&paths) {
        Ok(p) => p,
        Err(e) => return json!({ "ok": false, "error": e }),
    };
    let existing = match read_dir_names(&parent) {
        Ok(e) => e,
        Err(e) => return json!({ "ok": false, "error": e }),
    };

    let mut targets: HashSet<String> = HashSet::with_capacity(pairs.len());
    let mut changing_sources: HashSet<String> = HashSet::with_capacity(pairs.len());
    let mut ops: Vec<(PathBuf, PathBuf)> = Vec::new();

    for pair in &pairs {
        let from_path = Path::new(&pair.from);
        if std::fs::symlink_metadata(from_path).is_err() {
            return json!({ "ok": false, "error": format!("Item não encontrado: {}", pair.from) });
        }
        if let Err(e) = validate_file_name(&pair.to_name) {
            return json!({ "ok": false, "error": format!("Nome inválido '{}': {}", pair.to_name, e) });
        }
        if !targets.insert(pair.to_name.clone()) {
            return json!({ "ok": false, "error": format!("Nome duplicado no lote: {}", pair.to_name) });
        }
        let orig_name = from_path
            .file_name()
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_default();
        if pair.to_name != orig_name {
            changing_sources.insert(orig_name);
            ops.push((from_path.to_path_buf(), parent.join(&pair.to_name)));
        }
    }

    for (_, to) in &ops {
        let to_name = to.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
        if existing.contains(&to_name) && !changing_sources.contains(&to_name) {
            return json!({ "ok": false, "error": format!("Já existe um item com o nome '{}'", to_name) });
        }
    }

    if ops.is_empty() {
        return json!({ "ok": true, "renamed": [] });
    }

    match execute_two_phase(&ops, &parent, &existing, file_ops::rename_no_replace) {
        Ok(renamed) => {
            let items: Vec<Value> = renamed
                .into_iter()
                .map(|(from, to)| json!({ "from": from.to_string_lossy(), "to": to.to_string_lossy() }))
                .collect();
            json!({ "ok": true, "renamed": items })
        }
        Err(e) => json!({ "ok": false, "error": e }),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering};

    fn scratch(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("kappa-batch-rename-{}-{}", name, std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn mkfile(dir: &Path, name: &str, content: &str) -> String {
        let p = dir.join(name);
        std::fs::write(&p, content).unwrap();
        p.to_string_lossy().into_owned()
    }

    #[test]
    fn mode_replace_literal_and_regex() {
        let dir = scratch("replace");
        let a = mkfile(&dir, "foto_01.jpg", "1");
        let b = mkfile(&dir, "foto_02.jpg", "2");

        let spec = json!({ "mode": "replace", "find": "foto_", "replace": "img_", "regex": false }).to_string();
        let res = plan(&spec, &[a.clone(), b.clone()]);
        assert_eq!(res["ok"], true);
        assert_eq!(res["items"][0]["to_name"], "img_01.jpg");
        assert_eq!(res["items"][0]["status"], "ok");
        assert_eq!(res["items"][1]["to_name"], "img_02.jpg");

        let re_spec = json!({ "mode": "replace", "find": r"(\d+)", "replace": "N$1", "regex": true }).to_string();
        let res = plan(&re_spec, &[a.clone(), b.clone()]);
        assert_eq!(res["ok"], true);
        assert_eq!(res["items"][0]["to_name"], "foto_N01.jpg");
        assert_eq!(res["items"][1]["to_name"], "foto_N02.jpg");

        let bad_re = json!({ "mode": "replace", "find": "(", "replace": "x", "regex": true }).to_string();
        assert_eq!(plan(&bad_re, &[a])["ok"], false);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn mode_number_with_padding_and_name_token() {
        let dir = scratch("number");
        let a = mkfile(&dir, "a#1.jpg", "1");
        let b = mkfile(&dir, "b.png", "2");

        let spec = json!({ "mode": "number", "pattern": "Foto-###-{name}", "start": 7 }).to_string();
        let res = plan(&spec, &[a, b]);
        assert_eq!(res["ok"], true);
        // `#` vindo de `{name}` não pode ser substituído por número
        assert_eq!(res["items"][0]["to_name"], "Foto-007-a#1.jpg");
        assert_eq!(res["items"][0]["status"], "ok");
        assert_eq!(res["items"][1]["to_name"], "Foto-008-b.png");
        assert_eq!(res["items"][1]["status"], "ok");

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn mode_case_and_ext() {
        let dir = scratch("case_ext");
        let a = mkfile(&dir, "minha foto-LEGAL.JPG", "1");
        let b = mkfile(&dir, "notas.txt", "2");

        let lower = plan(&json!({ "mode": "case", "case": "lower" }).to_string(), &[a.clone()]);
        assert_eq!(lower["items"][0]["to_name"], "minha foto-legal.jpg");

        let upper = plan(&json!({ "mode": "case", "case": "upper" }).to_string(), &[a.clone()]);
        assert_eq!(upper["items"][0]["to_name"], "MINHA FOTO-LEGAL.JPG");

        let title = plan(&json!({ "mode": "case", "case": "title" }).to_string(), &[a.clone()]);
        assert_eq!(title["items"][0]["to_name"], "Minha Foto-Legal.jpg");

        let ext = plan(&json!({ "mode": "ext", "ext": ".md" }).to_string(), &[b.clone()]);
        assert_eq!(ext["items"][0]["to_name"], "notas.md");

        let no_ext = plan(&json!({ "mode": "ext", "ext": "" }).to_string(), &[b]);
        assert_eq!(no_ext["items"][0]["to_name"], "notas");

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn swap_a_and_b_works_in_two_phases() {
        let dir = scratch("swap");
        let a = mkfile(&dir, "a.txt", "AAA");
        let b = mkfile(&dir, "b.txt", "BBB");

        let pairs = json!([
            { "from": a, "to_name": "b.txt" },
            { "from": b, "to_name": "a.txt" }
        ])
        .to_string();
        let res = apply(&pairs);
        assert_eq!(res["ok"], true);
        assert_eq!(res["renamed"].as_array().unwrap().len(), 2);
        assert_eq!(std::fs::read_to_string(dir.join("a.txt")).unwrap(), "BBB");
        assert_eq!(std::fs::read_to_string(dir.join("b.txt")).unwrap(), "AAA");

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn duplicate_exists_invalid_and_mixed_dirs_block_all() {
        let dir = scratch("block");
        let other = scratch("block-other");
        let a = mkfile(&dir, "a.txt", "A");
        let b = mkfile(&dir, "b.txt", "B");
        let _keep = mkfile(&dir, "keep.txt", "KEEP");
        let c = mkfile(&other, "c.txt", "C");

        // Pastas diferentes
        let mixed = plan(&json!({ "mode": "replace", "find": "a", "replace": "x" }).to_string(), &[a.clone(), c]);
        assert_eq!(mixed["ok"], false);

        // Duplicado no lote
        let dup_spec = json!({ "mode": "number", "pattern": "mesmo", "start": 1 }).to_string();
        let dup = plan(&dup_spec, &[a.clone(), b.clone()]);
        assert_eq!(dup["items"][0]["status"], "duplicate");
        assert_eq!(dup["items"][1]["status"], "duplicate");
        let dup_apply = apply(&json!([
            { "from": a, "to_name": "mesmo.txt" },
            { "from": b, "to_name": "mesmo.txt" }
        ]).to_string());
        assert_eq!(dup_apply["ok"], false);
        assert!(dir.join("a.txt").exists() && dir.join("b.txt").exists());

        // Já existe fora do lote
        let ex_spec = json!({ "mode": "replace", "find": "a", "replace": "keep" }).to_string();
        let ex = plan(&ex_spec, &[a.clone()]);
        assert_eq!(ex["items"][0]["status"], "exists");
        let ex_apply = apply(&json!([
            { "from": a, "to_name": "keep.txt" },
            { "from": b, "to_name": "novo.txt" }
        ]).to_string());
        assert_eq!(ex_apply["ok"], false);
        assert!(dir.join("a.txt").exists() && dir.join("b.txt").exists());
        assert!(!dir.join("novo.txt").exists());

        // Inválido
        let inv_spec = json!({ "mode": "replace", "find": "a.txt", "replace": "../evil" }).to_string();
        let inv = plan(&inv_spec, &[a.clone()]);
        assert_eq!(inv["items"][0]["status"], "invalid");
        let inv_apply = apply(&json!([
            { "from": a, "to_name": "../evil" },
            { "from": b, "to_name": "ok.txt" }
        ]).to_string());
        assert_eq!(inv_apply["ok"], false);
        assert!(dir.join("a.txt").exists() && !dir.join("ok.txt").exists());

        let _ = std::fs::remove_dir_all(&dir);
        let _ = std::fs::remove_dir_all(&other);
    }

    #[test]
    fn rollback_restores_all_files_when_phase_two_fails() {
        let dir = scratch("rollback");
        let a = PathBuf::from(mkfile(&dir, "a.txt", "A"));
        let b = PathBuf::from(mkfile(&dir, "b.txt", "B"));
        let ops = vec![
            (a.clone(), dir.join("b.txt")),
            (b.clone(), dir.join("a.txt")),
        ];
        let existing = read_dir_names(&dir).unwrap();
        let calls = AtomicUsize::new(0);

        // Falha na 4a chamada (2o rename da fase 2), depois de fase 1 completa e 1o item da fase 2 concluído
        let err = execute_two_phase(&ops, &dir, &existing, |from, to| {
            let n = calls.fetch_add(1, Ordering::SeqCst);
            if n == 3 {
                return Err(std::io::Error::new(std::io::ErrorKind::PermissionDenied, "falha simulada"));
            }
            file_ops::rename_no_replace(from, to)
        });

        assert!(err.is_err());
        assert_eq!(std::fs::read_to_string(&a).unwrap(), "A");
        assert_eq!(std::fs::read_to_string(&b).unwrap(), "B");
        assert_eq!(std::fs::read_dir(&dir).unwrap().count(), 2);

        let _ = std::fs::remove_dir_all(&dir);
    }
}
