use std::collections::HashMap;
use std::io::{Read, Write};
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant, UNIX_EPOCH};

use serde::Serialize;
use serde_json::json;
use walkdir::WalkDir;

use super::file_ops::{invalid, FileOperations};

const CHUNK: usize = 1024 * 1024;
const EMIT_EVERY: Duration = Duration::from_millis(100);

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum TransferMode {
    Copy,
    Move,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ConflictPolicy {
    Rename,
    Skip,
    Replace,
}

#[derive(Debug, Clone, Serialize)]
pub struct ConflictInfo {
    pub name: String,
    pub src: PathBuf,
    pub existing: PathBuf,
    pub src_is_dir: bool,
    pub existing_is_dir: bool,
    pub src_size: u64,
    pub existing_size: u64,
    pub src_mtime: i64,
    pub existing_mtime: i64,
}

fn meta_mtime_secs(meta: &std::fs::Metadata) -> i64 {
    meta.modified()
        .ok()
        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

/// Pré-checagem pura de colisões entre `sources` e os itens já presentes em `dst_dir`.
pub fn conflicts(sources: &[PathBuf], dst_dir: &Path) -> Vec<ConflictInfo> {
    let mut out = Vec::new();
    for src in sources {
        let Some(file_name) = src.file_name() else { continue };
        let existing = dst_dir.join(file_name);
        let Ok(ex_meta) = std::fs::symlink_metadata(&existing) else { continue };
        let Ok(src_meta) = std::fs::symlink_metadata(src) else { continue };
        let src_is_dir = src_meta.is_dir();
        let existing_is_dir = ex_meta.is_dir();
        out.push(ConflictInfo {
            name: file_name.to_string_lossy().to_string(),
            src: src.clone(),
            existing,
            src_is_dir,
            existing_is_dir,
            src_size: if src_is_dir { 0 } else { src_meta.len() },
            existing_size: if existing_is_dir { 0 } else { ex_meta.len() },
            src_mtime: meta_mtime_secs(&src_meta),
            existing_mtime: meta_mtime_secs(&ex_meta),
        });
    }
    out
}

/// Lê o mapa JSON `{"nome":"rename|skip|replace"}` vindo da flag `--policy`.
pub fn parse_policy_json(raw: &str) -> std::io::Result<HashMap<String, ConflictPolicy>> {
    let map: HashMap<String, String> =
        serde_json::from_str(raw).map_err(|_| invalid("Política de conflito inválida"))?;
    let mut out = HashMap::with_capacity(map.len());
    for (name, val) in map {
        let policy = match val.as_str() {
            "rename" => ConflictPolicy::Rename,
            "skip" => ConflictPolicy::Skip,
            "replace" => ConflictPolicy::Replace,
            _ => return Err(invalid(format!("Política desconhecida para '{name}': {val}"))),
        };
        out.insert(name, policy);
    }
    Ok(out)
}

/// Cópia/movimentação em lote que emite eventos JSON (um por linha) no stdout:
/// `start`, `progress`, `done` e `error`. Alimenta o cartão de progresso do Kappa.
pub struct Transfer {
    mode: TransferMode,
    total: u64,
    done: u64,
    items: usize,
    index: usize,
    name: String,
    dest: PathBuf,
    started: Instant,
    last_emit: Instant,
}

trait ModeBits {
    fn mode_bits(&self) -> u32;
}

impl ModeBits for std::fs::Permissions {
    fn mode_bits(&self) -> u32 {
        std::os::unix::fs::PermissionsExt::mode(self) & 0o7777
    }
}

pub(crate) fn emit(value: serde_json::Value) {
    let mut out = std::io::stdout().lock();
    let _ = writeln!(out, "{}", value);
    let _ = out.flush();
}

fn tree_size(path: &Path) -> u64 {
    WalkDir::new(path)
        .into_iter()
        .filter_map(|e| e.ok())
        .filter(|e| e.file_type().is_file())
        .filter_map(|e| e.metadata().ok())
        .map(|m| m.len())
        .sum()
}

impl Transfer {
    #[cfg(test)]
    pub fn run(mode: TransferMode, sources: &[PathBuf], dst_dir: &Path) -> std::io::Result<Vec<PathBuf>> {
        Self::run_with(mode, sources, dst_dir, |_| ConflictPolicy::Rename)
    }

    pub fn run_with(
        mode: TransferMode,
        sources: &[PathBuf],
        dst_dir: &Path,
        policy_for: impl Fn(&str) -> ConflictPolicy,
    ) -> std::io::Result<Vec<PathBuf>> {
        Self::run_with_trash(mode, sources, dst_dir, policy_for, |p| {
            FileOperations::move_to_trash(p)
                .map_err(|e| std::io::Error::new(std::io::ErrorKind::Other, e.to_string()))
        })
    }

    pub(crate) fn run_with_trash(
        mode: TransferMode,
        sources: &[PathBuf],
        dst_dir: &Path,
        policy_for: impl Fn(&str) -> ConflictPolicy,
        trash_fn: impl Fn(&Path) -> std::io::Result<()>,
    ) -> std::io::Result<Vec<PathBuf>> {
        std::fs::create_dir_all(dst_dir)?;
        for src in sources {
            if !src.exists() {
                return Err(std::io::Error::new(std::io::ErrorKind::NotFound, format!("Origem não encontrada: {}", src.display())));
            }
            FileOperations::ensure_not_into_self(src, dst_dir)?;
        }

        let policies: Vec<ConflictPolicy> = sources
            .iter()
            .map(|s| {
                let name = s.file_name().map(|n| n.to_string_lossy().to_string()).unwrap_or_default();
                policy_for(&name)
            })
            .collect();

        let total: u64 = sources
            .iter()
            .zip(policies.iter())
            .filter(|(s, p)| {
                if **p != ConflictPolicy::Skip {
                    return true;
                }
                match s.file_name() {
                    Some(n) => std::fs::symlink_metadata(dst_dir.join(n)).is_err(),
                    None => true,
                }
            })
            .map(|(s, _)| match std::fs::symlink_metadata(s) {
                Ok(m) if m.is_dir() => tree_size(s),
                Ok(m) if m.is_file() => m.len(),
                _ => 0,
            })
            .sum();
        let now = Instant::now();
        let mut t = Transfer {
            mode,
            total,
            done: 0,
            items: sources.len(),
            index: 0,
            name: String::new(),
            dest: dst_dir.to_path_buf(),
            started: now,
            last_emit: now - EMIT_EVERY,
        };

        emit(json!({
            "event": "start",
            "mode": if mode == TransferMode::Copy { "copy" } else { "move" },
            "total": total,
            "items": sources.len(),
            "dest": dst_dir,
        }));

        let mut results = Vec::new();
        let mut skipped: u64 = 0;
        for (i, src) in sources.iter().enumerate() {
            t.index = i;
            let file_name = src.file_name().ok_or_else(|| std::io::Error::new(std::io::ErrorKind::InvalidInput, "Nome de arquivo inválido"))?;
            let name_str = file_name.to_string_lossy().to_string();
            t.name = name_str;
            let src_meta = std::fs::symlink_metadata(src)?;
            let is_real_dir = src_meta.is_dir();
            let direct = dst_dir.join(file_name);
            let existing_meta = std::fs::symlink_metadata(&direct).ok();

            let target = match existing_meta {
                None => FileOperations::find_unique_target_path(dst_dir, file_name, is_real_dir),
                Some(ex_meta) => match policies[i] {
                    ConflictPolicy::Skip => {
                        skipped += 1;
                        continue;
                    }
                    ConflictPolicy::Replace => {
                        // Replace só para arquivo regular sobre arquivo regular; demais casos viram Rename.
                        if src_meta.file_type().is_file() && ex_meta.file_type().is_file() {
                            trash_fn(&direct)?;
                            direct
                        } else {
                            FileOperations::find_unique_target_path(dst_dir, file_name, is_real_dir)
                        }
                    }
                    ConflictPolicy::Rename => {
                        FileOperations::find_unique_target_path(dst_dir, file_name, is_real_dir)
                    }
                },
            };

            t.dest = target.clone();
            t.progress(true);
            if let Err(e) = t.transfer_one(src, &target) {
                // Nunca deixa uma cópia pela metade para trás (a origem continua intacta)
                t.remove_partial(&target);
                return Err(e);
            }
            results.push(target);
        }

        t.progress(true);
        emit(json!({
            "event": "done",
            "paths": results,
            "bytes": t.done,
            "seconds": t.started.elapsed().as_secs_f64(),
            "skipped": skipped,
        }));
        Ok(results)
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

    /// Remove o destino criado por esta operação depois de uma falha
    fn remove_partial(&self, target: &Path) {
        match std::fs::symlink_metadata(target) {
            Ok(m) if m.is_dir() => { let _ = std::fs::remove_dir_all(target); }
            Ok(_) => { let _ = std::fs::remove_file(target); }
            Err(_) => {}
        }
    }

    fn transfer_one(&mut self, src: &Path, target: &Path) -> std::io::Result<()> {
        if self.mode == TransferMode::Move {
            // Mesmo sistema de arquivos: renomear é instantâneo
            // Sem sobrescrever: se alguém criou `target` entre a escolha do nome e agora, o rename falha e cai na cópia
            if super::file_ops::rename_no_replace(src, target).is_ok() {
                self.done += if target.is_dir() { tree_size(target) } else { target.metadata().map(|m| m.len()).unwrap_or(0) };
                return Ok(());
            }
        }

        let ty = std::fs::symlink_metadata(src)?.file_type();
        // Mover entre discos copia e depois apaga a origem; se dentro dela houver outro disco montado,
        // apagar a origem esvaziaria esse outro disco. Recusa antes de copiar qualquer coisa.
        if self.mode == TransferMode::Move && ty.is_dir() && super::file_ops::contains_mount(src) {
            return Err(std::io::Error::new(std::io::ErrorKind::InvalidInput, "A pasta contém um ponto de montagem (disco ou compartilhamento); copie em vez de mover"));
        }
        if ty.is_symlink() {
            // Links são recriados como links, nunca seguidos (evita copiar o que está fora da árvore)
            std::os::unix::fs::symlink(std::fs::read_link(src)?, target)?;
        } else if ty.is_dir() {
            self.copy_dir(src, target)?;
        } else if ty.is_file() {
            self.copy_file(src, target)?;
        } else {
            return Err(std::io::Error::new(std::io::ErrorKind::InvalidInput, "Tipo de arquivo não suportado (pipe, socket ou dispositivo)"));
        }

        if self.mode == TransferMode::Move {
            if ty.is_dir() {
                std::fs::remove_dir_all(src)?;
            } else {
                std::fs::remove_file(src)?;
            }
        }
        Ok(())
    }

    fn copy_dir(&mut self, src: &Path, dst: &Path) -> std::io::Result<()> {
        // A pasta nasce privada (0700) e só recebe as permissões da origem depois de copiar o conteúdo:
        // assim uma pasta 0700 nunca fica visível a outros durante nem depois da cópia
        std::os::unix::fs::DirBuilderExt::mode(&mut std::fs::DirBuilder::new(), 0o700).create(dst)?;
        let src_mode = std::fs::symlink_metadata(src)?.permissions().mode_bits() & 0o777;
        for entry in std::fs::read_dir(src)? {
            let entry = entry?;
            let ty = entry.file_type()?;
            let child_dst = dst.join(entry.file_name());
            if ty.is_symlink() {
                let link = std::fs::read_link(entry.path())?;
                std::os::unix::fs::symlink(link, &child_dst)?;
            } else if ty.is_dir() {
                self.copy_dir(&entry.path(), &child_dst)?;
            } else if ty.is_file() {
                self.copy_file(&entry.path(), &child_dst)?;
            }
            // pipes, sockets e dispositivos são ignorados: abrir um pipe travaria a cópia
        }
        // Nunca copia setuid/setgid/sticky; o dono continua podendo entrar na pasta
        std::fs::set_permissions(dst, std::os::unix::fs::PermissionsExt::from_mode(src_mode | 0o700))?;
        if src_mode & 0o700 != 0o700 {
            // permissões restritivas da origem (ex.: 0500) são aplicadas por último
            std::fs::set_permissions(dst, std::os::unix::fs::PermissionsExt::from_mode(src_mode))?;
        }
        Ok(())
    }

    fn copy_file(&mut self, src: &Path, dst: &Path) -> std::io::Result<()> {
        // O_NOFOLLOW: se a origem virou um link simbólico depois da checagem, a abertura falha em vez de segui-lo
        let mut reader = std::fs::OpenOptions::new().read(true).custom_flags(libc::O_NOFOLLOW).open(src)?;
        // Cria já com as permissões da origem (sujeitas ao umask), sem janela de arquivo exposto
        let mode = reader.metadata()?.permissions().mode_bits() & 0o777;
        let mut writer = std::fs::OpenOptions::new().write(true).create_new(true).mode(mode).open(dst)?;
        let expected = reader.metadata()?.len();
        let mut copied: u64 = 0;
        let mut buf = vec![0u8; CHUNK];
        loop {
            let n = reader.read(&mut buf)?;
            if n == 0 {
                break;
            }
            writer.write_all(&buf[..n])?;
            copied += n as u64;
            self.done += n as u64;
            self.progress(false);
        }
        writer.flush()?;
        // Só considera o arquivo copiado depois de ele estar no disco; em "mover" isso vem antes de apagar a origem
        writer.sync_all()?;
        if copied != expected {
            return Err(std::io::Error::new(std::io::ErrorKind::InvalidData, "O arquivo mudou durante a cópia; a origem foi mantida"));
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn scratch(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("kappa-transfer-{}-{}", name, std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn copies_file_and_tree_with_unique_names() {
        let root = scratch("copy");
        let dst = root.join("dst");
        std::fs::create_dir_all(root.join("tree/inner")).unwrap();
        std::fs::write(root.join("tree/inner/a.txt"), "hello").unwrap();
        std::fs::write(root.join("f.txt"), "data").unwrap();

        let out = Transfer::run(TransferMode::Copy, &[root.join("f.txt"), root.join("tree")], &dst).unwrap();
        assert_eq!(out.len(), 2);
        assert_eq!(std::fs::read_to_string(dst.join("tree/inner/a.txt")).unwrap(), "hello");

        let again = Transfer::run(TransferMode::Copy, &[root.join("f.txt")], &dst).unwrap();
        assert!(again[0].ends_with("f (1).txt"));
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn move_removes_source_and_refuses_folder_into_itself() {
        let root = scratch("move");
        std::fs::create_dir_all(root.join("d")).unwrap();
        std::fs::write(root.join("d/x"), "1").unwrap();
        assert!(Transfer::run(TransferMode::Move, &[root.join("d")], &root.join("d")).is_err());

        let dst = root.join("out");
        Transfer::run(TransferMode::Move, &[root.join("d")], &dst).unwrap();
        assert!(!root.join("d").exists());
        assert!(dst.join("d/x").exists());
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn symlinks_are_copied_as_links_and_pipes_are_skipped() {
        let root = scratch("links");
        let dst = root.join("dst");
        std::fs::create_dir_all(root.join("outside")).unwrap();
        std::fs::write(root.join("outside/secret"), "s").unwrap();
        std::fs::create_dir_all(root.join("tree")).unwrap();
        std::os::unix::fs::symlink(root.join("outside"), root.join("tree/link")).unwrap();
        std::process::Command::new("mkfifo").arg(root.join("tree/pipe")).status().unwrap();

        Transfer::run(TransferMode::Copy, &[root.join("tree")], &dst).unwrap();
        let copied = dst.join("tree/link");
        assert!(std::fs::symlink_metadata(&copied).unwrap().file_type().is_symlink());
        assert!(!dst.join("tree/pipe").exists());
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn copied_folders_keep_private_modes_and_drop_special_bits() {
        use std::os::unix::fs::PermissionsExt;
        let root = scratch("modes");
        let dst = root.join("dst");
        std::fs::create_dir_all(root.join("ssh")).unwrap();
        std::fs::write(root.join("ssh/key"), "k").unwrap();
        std::fs::write(root.join("ssh/pub"), "p").unwrap();
        std::fs::set_permissions(root.join("ssh/key"), std::fs::Permissions::from_mode(0o600)).unwrap();
        std::fs::set_permissions(root.join("ssh/pub"), std::fs::Permissions::from_mode(0o4755)).unwrap();
        std::fs::set_permissions(root.join("ssh"), std::fs::Permissions::from_mode(0o700)).unwrap();

        Transfer::run(TransferMode::Copy, &[root.join("ssh")], &dst).unwrap();
        let mode = |p: &str| std::fs::metadata(dst.join(p)).unwrap().permissions().mode() & 0o7777;
        assert_eq!(mode("ssh"), 0o700, "pasta privada continua privada");
        assert_eq!(mode("ssh/key"), 0o600);
        assert_eq!(mode("ssh/pub") & 0o7000, 0, "setuid não é copiado");
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn failed_copy_leaves_no_partial_target_and_keeps_source() {
        use std::os::unix::fs::PermissionsExt;
        let root = scratch("partial");
        let dst = root.join("dst");
        std::fs::create_dir_all(root.join("tree")).unwrap();
        std::fs::write(root.join("tree/ok.txt"), "ok").unwrap();
        std::fs::write(root.join("tree/locked.txt"), "secret").unwrap();
        std::fs::set_permissions(root.join("tree/locked.txt"), std::fs::Permissions::from_mode(0o000)).unwrap();

        // Ilegível: a cópia falha no meio. Rodando como root isso não falharia, então só valida quando falha.
        let res = Transfer::run(TransferMode::Copy, &[root.join("tree")], &dst);
        std::fs::set_permissions(root.join("tree/locked.txt"), std::fs::Permissions::from_mode(0o600)).unwrap();
        if res.is_err() {
            assert!(!dst.join("tree").exists(), "nenhuma cópia parcial pode sobrar");
            assert!(root.join("tree/ok.txt").exists(), "a origem continua inteira");
            assert!(root.join("tree/locked.txt").exists());
        }
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn move_refuses_folders_that_contain_mounts() {
        // /proc é montagem: "mover" qualquer pasta que a contenha (a raiz) precisa ser recusado antes de tocar em nada
        let dst = scratch("mountmove");
        assert!(Transfer::run(TransferMode::Move, &[PathBuf::from("/")], &dst).is_err());
        let _ = std::fs::remove_dir_all(&dst);
    }

    #[test]
    fn hostile_names_copy_exactly() {
        let root = scratch("hostile");
        let dst = root.join("dst");
        let names = ["-rf", "$(touch PWNED)", "@etc-passwd", "a; touch PWNED", "<img src=x>"];
        let srcs: Vec<PathBuf> = names.iter().map(|n| { let p = root.join(n); std::fs::write(&p, n).unwrap(); p }).collect();
        let out = Transfer::run(TransferMode::Copy, &srcs, &dst).unwrap();
        for (o, n) in out.iter().zip(names) {
            assert_eq!(o.file_name().unwrap().to_string_lossy(), n);
            assert_eq!(std::fs::read_to_string(o).unwrap(), n);
        }
        assert!(!root.join("PWNED").exists() && !dst.join("PWNED").exists());
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn skip_leaves_existing_untouched() {
        let root = scratch("skip");
        let dst = root.join("dst");
        std::fs::create_dir_all(&dst).unwrap();
        std::fs::write(root.join("a.txt"), "new").unwrap();
        std::fs::write(dst.join("a.txt"), "old").unwrap();

        let out = Transfer::run_with(
            TransferMode::Copy,
            &[root.join("a.txt")],
            &dst,
            |_| ConflictPolicy::Skip,
        ).unwrap();
        assert!(out.is_empty());
        assert_eq!(std::fs::read_to_string(dst.join("a.txt")).unwrap(), "old");
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn replace_trashes_existing_file_before_copy() {
        use std::cell::RefCell;
        let root = scratch("replace");
        let dst = root.join("dst");
        std::fs::create_dir_all(&dst).unwrap();
        std::fs::write(root.join("a.txt"), "new-content").unwrap();
        std::fs::write(dst.join("a.txt"), "old-content").unwrap();

        let trashed = RefCell::new(Vec::<PathBuf>::new());
        let out = Transfer::run_with_trash(
            TransferMode::Copy,
            &[root.join("a.txt")],
            &dst,
            |_| ConflictPolicy::Replace,
            |p| {
                trashed.borrow_mut().push(p.to_path_buf());
                std::fs::remove_file(p)
            },
        ).unwrap();
        assert_eq!(trashed.borrow().as_slice(), &[dst.join("a.txt")]);
        assert_eq!(out, vec![dst.join("a.txt")]);
        assert_eq!(std::fs::read_to_string(dst.join("a.txt")).unwrap(), "new-content");
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn replace_trash_failure_keeps_existing_file() {
        let root = scratch("replace-fail");
        let dst = root.join("dst");
        std::fs::create_dir_all(&dst).unwrap();
        std::fs::write(root.join("a.txt"), "new-content").unwrap();
        std::fs::write(dst.join("a.txt"), "old-content").unwrap();

        let res = Transfer::run_with_trash(
            TransferMode::Copy,
            &[root.join("a.txt")],
            &dst,
            |_| ConflictPolicy::Replace,
            |_| Err(std::io::Error::new(std::io::ErrorKind::Other, "lixeira indisponível")),
        );
        assert!(res.is_err());
        assert_eq!(std::fs::read_to_string(dst.join("a.txt")).unwrap(), "old-content");
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn replace_dir_over_dir_or_mixed_types_renames() {
        use std::cell::Cell;
        let root = scratch("replace-dir");
        let dst = root.join("dst");
        std::fs::create_dir_all(root.join("d")).unwrap();
        std::fs::write(root.join("d/new.txt"), "n").unwrap();
        std::fs::create_dir_all(dst.join("d")).unwrap();
        std::fs::write(dst.join("d/old.txt"), "o").unwrap();

        let called = Cell::new(false);
        let out = Transfer::run_with_trash(
            TransferMode::Copy,
            &[root.join("d")],
            &dst,
            |_| ConflictPolicy::Replace,
            |_| {
                called.set(true);
                Err(std::io::Error::new(std::io::ErrorKind::Other, "não deveria chamar lixeira"))
            },
        ).unwrap();
        assert!(!called.get());
        assert!(out[0].ends_with("d (1)"));
        assert!(dst.join("d/old.txt").exists());
        assert!(dst.join("d (1)/new.txt").exists());

        // arquivo sobre pasta também vira rename
        std::fs::write(root.join("mix"), "file").unwrap();
        std::fs::create_dir_all(dst.join("mix")).unwrap();
        let out2 = Transfer::run_with_trash(
            TransferMode::Copy,
            &[root.join("mix")],
            &dst,
            |_| ConflictPolicy::Replace,
            |_| {
                called.set(true);
                Err(std::io::Error::new(std::io::ErrorKind::Other, "não deveria chamar lixeira"))
            },
        ).unwrap();
        assert!(!called.get());
        assert!(out2[0].ends_with("mix (1)"));
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn conflicts_reports_only_existing_entries() {
        let root = scratch("conflicts");
        let dst = root.join("dst");
        std::fs::create_dir_all(dst.join("dir")).unwrap();
        std::fs::create_dir_all(root.join("dir")).unwrap();
        std::fs::write(root.join("same.txt"), "12345").unwrap();
        std::fs::write(dst.join("same.txt"), "12").unwrap();
        std::fs::write(root.join("fresh.txt"), "x").unwrap();

        let list = conflicts(
            &[root.join("same.txt"), root.join("fresh.txt"), root.join("dir")],
            &dst,
        );
        assert_eq!(list.len(), 2);
        assert_eq!(list[0].name, "same.txt");
        assert!(!list[0].src_is_dir && !list[0].existing_is_dir);
        assert_eq!(list[0].src_size, 5);
        assert_eq!(list[0].existing_size, 2);
        assert_eq!(list[1].name, "dir");
        assert!(list[1].src_is_dir && list[1].existing_is_dir);
        let _ = std::fs::remove_dir_all(&root);
    }
}
