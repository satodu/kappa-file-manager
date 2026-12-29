mod core;
mod ops;

use std::env;
use std::path::PathBuf;
use std::path::Path;
use std::process::Command;
use std::sync::atomic::AtomicBool;
use std::sync::Arc;

use core::{
    FolderLoader, SortDirection, SortField,
    path_resolver::PathResolver,
    places::Places,
    search::{SearchEngine, SearchFilter, SearchScope},
};
use ops::file_ops::{self, FileOperations};

#[tokio::main]
async fn main() {
    let args: Vec<String> = env::args().collect();

    // Um gerenciador de arquivos como root transforma qualquer corrida ou link malicioso em escalada de privilégio
    if !ops::file_ops::root_allowed(unsafe { libc::geteuid() }, env::var_os("KAPPA_ALLOW_ROOT").is_some()) {
        println!("{}", serde_json::json!({ "ok": false, "event": "error", "error": "O Kappa não deve rodar como root (use o seu usuário comum)" }));
        eprintln!("Kappa recusa rodar como root. Defina KAPPA_ALLOW_ROOT=1 apenas se tiver certeza.");
        std::process::exit(1);
    }

    if args.len() > 1 {
        match args[1].as_str() {
            "--list-json" => {
                let target = args.get(2).map(PathBuf::from).unwrap_or_else(|| {
                    dirs::home_dir().unwrap_or_else(|| PathBuf::from("/"))
                });
                let show_hidden = args.iter().any(|a| a == "--hidden");

                let sort_field = if args.iter().any(|a| a == "--sort-type") {
                    SortField::Type
                } else if args.iter().any(|a| a == "--sort-modified" || a == "--sort-date") {
                    SortField::Modified
                } else if args.iter().any(|a| a == "--sort-size") {
                    SortField::Size
                } else {
                    SortField::Name
                };

                let sort_direction = if args.iter().any(|a| a == "--desc") {
                    SortDirection::Descending
                } else {
                    SortDirection::Ascending
                };

                match FolderLoader::load_directory(&target, show_hidden, sort_field, sort_direction) {
                    Ok(content) => {
                        let json = serde_json::json!({
                            "path": content.current_path.to_string_lossy(),
                            "entries": content.entries,
                            "total": content.total_items,
                            "hidden": content.hidden_count,
                            "truncated": content.truncated,
                            "ok": true
                        });
                        println!("{}", json);
                    }
                    Err(e) => {
                        let json = serde_json::json!({
                            "ok": false,
                            "error": e.to_string(),
                            "path": target.to_string_lossy()
                        });
                        println!("{}", json);
                    }
                }
                return;
            }
            "--places-json" => {
                let standard = Places::get_standard_places();
                // Uso do disco (total/usado) só para discos locais montados; rede (KDE Connect) fica de fora
                let devices: Vec<serde_json::Value> = Places::get_devices()
                    .into_iter()
                    .map(|d| {
                        let mut v = serde_json::to_value(&d).unwrap_or_default();
                        if d.is_mounted && !d.is_network {
                            if let Some((total, used)) = core::places::disk_usage(&d.path) {
                                v["total_bytes"] = total.into();
                                v["used_bytes"] = used.into();
                            }
                        }
                        v
                    })
                    .collect();
                let json = serde_json::json!({
                    "places": standard,
                    "devices": devices,
                    "ok": true
                });
                println!("{}", json);
                return;
            }
            "--resolve-json" => {
                let input = args.get(2).map(|s| s.as_str()).unwrap_or("~");
                match PathResolver::resolve(input) {
                    Ok(path) => {
                        let json = serde_json::json!({
                            "ok": true,
                            "path": path.to_string_lossy()
                        });
                        println!("{}", json);
                    }
                    Err(err) => {
                        let json = serde_json::json!({
                            "ok": false,
                            "error": err
                        });
                        println!("{}", json);
                    }
                }
                return;
            }
            "--autocomplete-json" => {
                let partial = args.get(2).map(|s| s.as_str()).unwrap_or("");
                let suggestions = PathResolver::autocomplete(partial);
                let json = serde_json::json!({
                    "suggestions": suggestions,
                    "ok": true
                });
                println!("{}", json);
                return;
            }
            "--search-json" => {
                let root = args.get(2).map(PathBuf::from).unwrap_or_else(|| {
                    dirs::home_dir().unwrap_or_else(|| PathBuf::from("/"))
                });
                let query = args.get(3).cloned().unwrap_or_default();
                let token = Arc::new(AtomicBool::new(false));

                let results = SearchEngine::search(
                    root,
                    SearchFilter {
                        query,
                        scope: SearchScope::CurrentFolder,
                        kind_filter: None,
                    },
                    token,
                    50,
                )
                .await;

                let json = serde_json::json!({
                    "results": results.into_iter().map(|r| {
                        serde_json::json!({
                            "entry": r.entry,
                            "parent": r.parent_folder_display,
                            "indices": r.match_indices
                        })
                    }).collect::<Vec<_>>(),
                    "ok": true
                });
                println!("{}", json);
                return;
            }
            "--open" => {
                // --open <path> [--confirmed]: arquivos que podem executar código pedem confirmação antes
                if let Some(target) = args.get(2) {
                    let confirmed = args.iter().skip(3).any(|a| a == "--confirmed");
                    let result = FileOperations::require_abs_ok(target).and_then(|_| {
                        if !confirmed {
                            if let Some(reason) = file_ops::open_risk(Path::new(target)) {
                                println!("{}", serde_json::json!({ "ok": false, "needs_confirm": true, "reason": reason }));
                                return Ok(false);
                            }
                        }
                        // Padrão do Kappa por extensão: só vale para arquivo sem risco (o `kappa_default_for`
                        // recusa conteúdo executável e extensões de script/lançador)
                        if let Some(app) = ops::openwith::kappa_default_for(Path::new(target)) {
                            return ops::openwith::open_with(&app.id, target).map(|_| true);
                        }
                        FileOperations::open_default(target).map(|_| true)
                    });
                    match result {
                        Ok(true) => println!("{}", serde_json::json!({ "ok": true })),
                        Ok(false) => {}
                        Err(e) => println!("{}", serde_json::json!({ "ok": false, "error": format!("Erro ao abrir arquivo: {}", e) })),
                    }
                }
                return;
            }
            "--dashboard-json" => {
                // --dashboard-json: painel inicial (recentes, Downloads, lixeira), só leitura, sempre ok
                println!("{}", ops::dashboard::dashboard());
                return;
            }
            "--kde-status-json" => {
                // --kde-status-json <id>: bateria, rede celular e montagem de um dispositivo KDE Connect (só leitura)
                let id = args.get(2).map(|s| s.as_str()).unwrap_or("");
                println!("{}", ops::kdestatus::status(id).await);
                return;
            }
            "--start-from" => {
                // --start-from <pasta|arquivo|file://…>: duas linhas (pasta a abrir, item a selecionar) para o launcher
                match args.get(2).map(|a| ops::integration::start_from(a)) {
                    Some(Ok(lines)) => print!("{}", lines),
                    _ => std::process::exit(1),
                }
                return;
            }
            "--dbus-service" => {
                // Serviço org.freedesktop.FileManager1 (ativado pelo D-Bus; sai sozinho quando ocioso)
                if let Err(e) = ops::integration::run_dbus_service().await {
                    eprintln!("Kappa: serviço D-Bus encerrado: {}", e);
                    std::process::exit(1);
                }
                return;
            }
            "--portal-service" => {
                // Serviço org.freedesktop.impl.portal.FileChooser (ativado pelo D-Bus; sai quando ocioso)
                if let Err(e) = ops::portal::run_portal_service().await {
                    eprintln!("Kappa: serviço do portal encerrado: {}", e);
                    std::process::exit(1);
                }
                return;
            }
            "--picker-reply" => {
                // --picker-reply <token> <caminho>... | --cancel: grava a resposta do seletor (token de 32 hex)
                match args.get(2) {
                    Some(token) => match ops::portal::picker_reply(token, args.get(3..).unwrap_or(&[])) {
                        Ok(msg) => println!("{}", msg),
                        Err(e) => println!("{}", serde_json::json!({ "ok": false, "error": e.to_string() })),
                    },
                    None => println!("{}", serde_json::json!({ "ok": false, "error": "Token ausente" })),
                }
                return;
            }
            "--portal-status-json" => {
                println!("{}", ops::portal::portal_status());
                return;
            }
            "--set-portal" | "--unset-portal" => {
                let result = if args[1] == "--set-portal" { ops::portal::set_portal() } else { ops::portal::unset_portal() };
                match result {
                    Ok(msg) => println!("{}", msg),
                    Err(e) => {
                        eprintln!("Erro: {}", e);
                        std::process::exit(1);
                    }
                }
                return;
            }
            "--set-default" | "--unset-default" => {
                let result = if args[1] == "--set-default" { ops::integration::set_default() } else { ops::integration::unset_default() };
                match result {
                    Ok(msg) => println!("{}", msg),
                    Err(e) => {
                        eprintln!("Erro: {}", e);
                        std::process::exit(1);
                    }
                }
                return;
            }
            "--open-with-json" => {
                // --open-with-json <path> [--all]: apps do tipo do arquivo (padrão primeiro) ou todos os instalados
                let all = args.iter().skip(3).any(|a| a == "--all");
                match args.get(2) {
                    Some(target) => println!("{}", ops::openwith::list_json(target, all)),
                    None => println!("{}", serde_json::json!({ "ok": false, "error": "Caminho ausente", "apps": [] })),
                }
                return;
            }
            "--open-with" => {
                // --open-with <id.desktop> <path> [--remember]: --remember grava o app como padrão do Kappa
                // para a extensão do arquivo (só no Kappa; não mexe no padrão do sistema)
                if let (Some(id), Some(target)) = (args.get(2), args.get(3)) {
                    let remember = args.iter().skip(4).any(|a| a == "--remember");
                    let saved = if remember { Some(ops::openwith::remember(id, target)) } else { None };
                    match (saved, ops::openwith::open_with(id, target)) {
                        (Some(Err(e)), _) | (_, Err(e)) => println!("{}", serde_json::json!({ "ok": false, "error": e.to_string() })),
                        (Some(Ok(ext)), Ok(())) => println!("{}", serde_json::json!({ "ok": true, "remembered": ext })),
                        (None, Ok(())) => println!("{}", serde_json::json!({ "ok": true })),
                    }
                }
                return;
            }
            "--open-default-forget" => {
                // --open-default-forget <path>: esquece o padrão do Kappa da extensão (volta ao do sistema)
                match args.get(2).map(|t| ops::openwith::forget(t)) {
                    Some(Ok(())) => println!("{}", serde_json::json!({ "ok": true })),
                    Some(Err(e)) => println!("{}", serde_json::json!({ "ok": false, "error": e.to_string() })),
                    None => println!("{}", serde_json::json!({ "ok": false, "error": "Caminho ausente" })),
                }
                return;
            }
            "--exists-json" => {
                // --exists-json <path>...: {"ok":true,"existing":[...]} (só leitura; usado pelo Desfazer)
                let existing: Vec<String> = args[2..].iter()
                    .filter(|a| file_ops::require_absolute(a).is_ok() && std::fs::symlink_metadata(a).is_ok())
                    .cloned().collect();
                println!("{}", serde_json::json!({ "ok": true, "existing": existing }));
                return;
            }
            "--trash-list-json" => {
                println!("{}", ops::trash_view::list_json());
                return;
            }
            "--trash-restore" => {
                // --trash-restore <id>...: ids da listagem atual; conflito recusa sem sobrescrever
                println!("{}", ops::trash_view::restore(&args[2..]));
                return;
            }
            "--trash-restore-latest" => {
                // --trash-restore-latest <caminho_original> <desde_timestamp>: usado pelo Desfazer
                match (args.get(2), args.get(3).and_then(|s| s.parse::<i64>().ok())) {
                    (Some(path), Some(since)) => println!("{}", ops::trash_view::restore_latest(path, since)),
                    _ => println!("{}", serde_json::json!({ "ok": false, "error": "Argumentos inválidos" })),
                }
                return;
            }
            "--trash-purge" => {
                println!("{}", ops::trash_view::purge(&args[2..]));
                return;
            }
            "--trash-empty" => {
                println!("{}", ops::trash_view::empty());
                return;
            }
            "--trash" => {
                if let Some(target) = args.get(2) {
                    match FileOperations::move_to_trash(target) {
                        Ok(_) => println!("{}", serde_json::json!({ "ok": true })),
                        Err(e) => println!("{}", serde_json::json!({ "ok": false, "error": format!("Erro ao mover para lixeira: {}", e) })),
                    }
                }
                return;
            }
            "--delete" => {
                if let Some(target) = args.get(2) {
                    match FileOperations::delete_permanently(target) {
                        Ok(_) => println!("{}", serde_json::json!({ "ok": true })),
                        Err(e) => println!("{}", serde_json::json!({ "ok": false, "error": format!("Erro ao excluir: {}", e) })),
                    }
                }
                return;
            }
            "--compress" => {
                // --compress <zip|tar.gz> <out_dir> <nome-base|-> <origem>...
                if let (Some(fmt), Some(out_dir), Some(name)) = (args.get(2), args.get(3), args.get(4)) {
                    let fail = |msg: String| {
                        println!("{}", serde_json::json!({ "event": "error", "error": msg }));
                        std::process::exit(1);
                    };
                    let Some(format) = ops::archive::ArchiveFormat::parse(fmt) else { fail("Formato não suportado".into()); return; };
                    if !std::iter::once(out_dir).chain(args.iter().skip(5)).all(|a| file_ops::require_absolute(a).is_ok()) {
                        fail("Caminho precisa ser absoluto".into());
                    }
                    let sources: Vec<std::path::PathBuf> = args.iter().skip(5).map(std::path::PathBuf::from).collect();
                    let base = if name == "-" { None } else { Some(name.as_str()) };
                    if let Err(e) = ops::archive::compress(format, &sources, Path::new(out_dir), base) {
                        fail(e.to_string());
                    }
                }
                return;
            }
            "--extract" => {
                // --extract <arquivo> <out_dir>
                if let (Some(archive), Some(out_dir)) = (args.get(2), args.get(3)) {
                    let fail = |msg: String| {
                        println!("{}", serde_json::json!({ "event": "error", "error": msg }));
                        std::process::exit(1);
                    };
                    if file_ops::require_absolute(archive).is_err() || file_ops::require_absolute(out_dir).is_err() {
                        fail("Caminho precisa ser absoluto".into());
                    }
                    if let Err(e) = ops::archive::extract(Path::new(archive), Path::new(out_dir)) {
                        fail(e.to_string());
                    }
                }
                return;
            }
            "--transfer" => {
                // --transfer <copy|move> <dest_dir> [--policy <json {"nome":"rename|skip|replace"}>] <src>...
                if let (Some(mode), Some(dst)) = (args.get(2), args.get(3)) {
                    let (policy, first_src) = if args.get(4).map(String::as_str) == Some("--policy") {
                        match args.get(5).map(|raw| ops::transfer::parse_policy_json(raw)) {
                            Some(Ok(p)) => (p, 6),
                            _ => {
                                println!("{}", serde_json::json!({ "event": "error", "error": "Política de conflito inválida" }));
                                std::process::exit(1);
                            }
                        }
                    } else {
                        (std::collections::HashMap::new(), 4)
                    };
                    let all_abs = std::iter::once(dst).chain(args.iter().skip(first_src)).all(|a| file_ops::require_absolute(a).is_ok());
                    if !all_abs {
                        println!("{}", serde_json::json!({ "event": "error", "error": "Caminho precisa ser absoluto" }));
                        std::process::exit(1);
                    }
                    let sources: Vec<std::path::PathBuf> = args.iter().skip(first_src).map(std::path::PathBuf::from).collect();
                    let mode = if mode == "move" { ops::transfer::TransferMode::Move } else { ops::transfer::TransferMode::Copy };
                    let policy_for = |name: &str| policy.get(name).copied().unwrap_or(ops::transfer::ConflictPolicy::Rename);
                    if let Err(e) = ops::transfer::Transfer::run_with(mode, &sources, std::path::Path::new(dst), policy_for) {
                        println!("{}", serde_json::json!({ "event": "error", "error": e.to_string() }));
                        std::process::exit(1);
                    }
                }
                return;
            }
            "--conflicts-json" => {
                // --conflicts-json <dest_dir> <src>...: nomes que já existem no destino (pré-check do colar)
                let all_abs = args.len() > 3 && args.iter().skip(2).all(|a| file_ops::require_absolute(a).is_ok());
                if !all_abs {
                    println!("{}", serde_json::json!({ "ok": false, "error": "Caminho precisa ser absoluto" }));
                    return;
                }
                let sources: Vec<std::path::PathBuf> = args.iter().skip(3).map(std::path::PathBuf::from).collect();
                let list = ops::transfer::conflicts(&sources, std::path::Path::new(&args[2]));
                println!("{}", serde_json::json!({ "ok": true, "conflicts": list }));
                return;
            }
            "--preview-text" | "--preview-pdf" | "--props-json" | "--sha256" => {
                // Um caminho; cada função valida (absoluto, sem seguir link, só arquivo regular quando preciso)
                let v = match args.get(2) {
                    None => serde_json::json!({ "ok": false, "error": "Caminho ausente" }),
                    Some(p) => match args[1].as_str() {
                        "--preview-text" => ops::preview::preview_text(p),
                        "--preview-pdf" => ops::preview::preview_pdf(p),
                        "--props-json" => ops::props::props(p),
                        _ => ops::props::sha256(p),
                    },
                };
                println!("{}", v);
                return;
            }
            "--thumb" => {
                let v = match args.get(2) {
                    Some(p) => ops::thumbs::thumb(p),
                    None => serde_json::json!({ "ok": false, "error": "Caminho ausente" }),
                };
                println!("{}", v);
                return;
            }
            "--thumbs-clean" => {
                println!("{}", ops::thumbs::thumbs_clean());
                return;
            }
            "--preview-clean" => {
                println!("{}", ops::preview::preview_clean());
                return;
            }
            "--chmod" => {
                let v = match (args.get(2), args.get(3)) {
                    (Some(p), Some(m)) => ops::props::chmod(p, m),
                    _ => serde_json::json!({ "ok": false, "error": "Uso: --chmod <caminho> <octal>" }),
                };
                println!("{}", v);
                return;
            }
            "--symlink" => {
                let v = match (args.get(2), args.get(3), args.get(4)) {
                    (Some(t), Some(d), Some(n)) => ops::props::create_symlink(t, d, n),
                    _ => serde_json::json!({ "ok": false, "error": "Uso: --symlink <alvo> <pasta> <nome>" }),
                };
                println!("{}", v);
                return;
            }
            "--batch-rename-plan" => {
                let v = match args.get(2) {
                    Some(spec) => ops::batch_rename::plan(spec, &args[3..]),
                    None => serde_json::json!({ "ok": false, "error": "Especificação ausente" }),
                };
                println!("{}", v);
                return;
            }
            "--batch-rename-apply" => {
                let v = match args.get(2) {
                    Some(pairs) => ops::batch_rename::apply(pairs),
                    None => serde_json::json!({ "ok": false, "error": "Lista ausente" }),
                };
                println!("{}", v);
                return;
            }
            "--dir-size-json" => {
                // --dir-size-json <pasta>: soma sob demanda (sem seguir links, sem atravessar montagens, com teto)
                match args.get(2).map(|p| file_ops::require_absolute(p)) {
                    Some(Ok(_)) => {
                        let cancel = std::sync::atomic::AtomicBool::new(false);
                        let size = ops::dirsize::dir_size(std::path::Path::new(&args[2]), &cancel);
                        let mut v = serde_json::to_value(&size).unwrap_or_default();
                        v["ok"] = true.into();
                        println!("{}", v);
                    }
                    _ => println!("{}", serde_json::json!({ "ok": false, "error": "Caminho precisa ser absoluto" })),
                }
                return;
            }
            "--rename" => {
                if let (Some(old), Some(new_name)) = (args.get(2), args.get(3)) {
                    match FileOperations::rename_item(old, new_name) {
                        Ok(p) => println!("{}", serde_json::json!({ "ok": true, "path": p })),
                        Err(e) => {
                            eprintln!("Erro ao renomear: {}", e);
                            println!("{}", serde_json::json!({ "ok": false, "error": e.to_string() }));
                        }
                    }
                }
                return;
            }
            "--new-folder" => {
                if let (Some(parent), Some(name)) = (args.get(2), args.get(3)) {
                    match FileOperations::create_folder(parent, name) {
                        Ok(p) => println!("{}", serde_json::json!({ "ok": true, "path": p })),
                        Err(e) => {
                            eprintln!("Erro ao criar pasta: {}", e);
                            println!("{}", serde_json::json!({ "ok": false, "error": e.to_string() }));
                        }
                    }
                }
                return;
            }
            "--kde-share" => {
                if let (Some(dev), Some(target)) = (args.get(2), args.get(3)) {
                    if let Err(e) = FileOperations::kde_share(dev, target) {
                        eprintln!("Erro ao compartilhar via KDE Connect: {}", e);
                    }
                }
                return;
            }
            "--kde-ping" => {
                if let Some(dev) = args.get(2) {
                    let _ = FileOperations::kde_ping(dev);
                }
                return;
            }
            "--kde-ring" => {
                if let Some(dev) = args.get(2) {
                    let _ = FileOperations::kde_ring(dev);
                }
                return;
            }
            "--kde-clipboard" => {
                if let Some(dev) = args.get(2) {
                    let _ = FileOperations::kde_send_clipboard(dev);
                }
                return;
            }
            "--kde-mount" => {
                if let Some(dev) = args.get(2) {
                    let _ = FileOperations::kde_mount(dev);
                }
                return;
            }
            "--mount-device" => {
                if let Some(dev) = args.get(2) {
                    match FileOperations::mount_device(dev) {
                        Ok(p) => println!("{}", serde_json::json!({ "ok": true, "path": p })),
                        Err(e) => {
                            eprintln!("Erro ao montar dispositivo: {}", e);
                            println!("{}", serde_json::json!({ "ok": false, "error": e.to_string() }));
                        }
                    }
                }
                return;
            }
            "--eject-device" => {
                if let Some(dev) = args.get(2) {
                    let _ = FileOperations::eject_device(dev);
                    println!("{}", serde_json::json!({ "ok": true }));
                }
                return;
            }
            "--mtp-browse" => {
                // --mtp-browse <bus:devnum> [storage_id [nome_pasta_1 ... nome_pasta_n]]: storages, raiz ou a pasta final (por nome)
                let device = args.get(2).map(String::as_str).unwrap_or("");
                let storage = args.get(3).map(String::as_str);
                let folders: Vec<&str> = args.iter().skip(4).map(String::as_str).collect();
                println!("{}", ops::mtp::browse(device, storage, &folders));
                return;
            }
            "--mtp-ping" => {
                // --mtp-ping: só enumera o USB (não abre sessão); usado para detectar liga/desliga sem atrapalhar uma cópia
                println!("{}", ops::mtp::ping());
                return;
            }
            "--mtp-pull" | "--mtp-push" | "--mtp-relocate" => {
                // --mtp-pull <dev> <storage> <pasta_local> <copy|move> <caminho_no_celular>...
                // --mtp-push <dev> <storage> <pasta_no_celular|/> <copy|move> <caminho_local>...
                // --mtp-relocate <dev> <storage> <pasta_destino|/> <copy|move> <caminho_no_celular>...
                let a: Vec<&str> = args.iter().skip(2).map(String::as_str).collect();
                let result = if a.len() < 5 {
                    Err("Argumentos insuficientes".to_string())
                } else {
                    match args[1].as_str() {
                        "--mtp-pull" => ops::mtp_xfer::pull(a[0], a[1], a[2], a[3], &a[4..]),
                        "--mtp-push" => ops::mtp_xfer::push(a[0], a[1], a[2], a[3], &a[4..]),
                        _ => ops::mtp_xfer::relocate(a[0], a[1], a[2], a[3], &a[4..]),
                    }
                };
                if let Err(e) = result {
                    println!("{}", serde_json::json!({ "event": "error", "error": e }));
                    std::process::exit(1);
                }
                return;
            }
            "--mtp-delete" => {
                // --mtp-delete <dev> <storage> <caminho_no_celular>...: exclusão permanente no celular
                let a: Vec<&str> = args.iter().skip(2).map(String::as_str).collect();
                let out = if a.len() < 3 {
                    serde_json::json!({ "ok": false, "error": "Argumentos insuficientes" })
                } else {
                    match ops::mtp_xfer::delete(a[0], a[1], &a[2..]) {
                        Ok(n) => serde_json::json!({ "ok": true, "deleted": n }),
                        Err(e) => serde_json::json!({ "ok": false, "error": e }),
                    }
                };
                println!("{}", out);
                return;
            }
            "--mtp-rename" | "--mtp-mkdir" => {
                // --mtp-rename <dev> <storage> <caminho> <novo_nome> | --mtp-mkdir <dev> <storage> <pasta_pai|/> <nome>
                let a: Vec<&str> = args.iter().skip(2).map(String::as_str).collect();
                let out = if a.len() < 4 {
                    serde_json::json!({ "ok": false, "error": "Argumentos insuficientes" })
                } else {
                    let r = if args[1] == "--mtp-rename" { ops::mtp_xfer::rename(a[0], a[1], a[2], a[3]) } else { ops::mtp_xfer::mkdir(a[0], a[1], a[2], a[3]) };
                    match r {
                        Ok(name) => serde_json::json!({ "ok": true, "name": name }),
                        Err(e) => serde_json::json!({ "ok": false, "error": e }),
                    }
                };
                println!("{}", out);
                return;
            }
            "--mtp-clean" => {
                ops::mtp_xfer::clean_open_cache();
                return;
            }
            "--mtp-json" => {
                // --mtp-json: celulares em modo MTP ligados (só leitura, via libmtp)
                println!("{}", ops::mtp::list());
                return;
            }
            "--cloud-json" => {
                println!("{}", ops::cloud::list());
                return;
            }
            "--cloud-mount" => {
                let name = args.get(2).map(String::as_str).unwrap_or("");
                match ops::cloud::mount(name) {
                    Ok(p) => println!("{}", serde_json::json!({ "ok": true, "path": p })),
                    Err(e) => println!("{}", serde_json::json!({ "ok": false, "kind": format!("{:?}", e.kind()), "error": e.to_string() })),
                }
                return;
            }
            "--cloud-unmount" => {
                let name = args.get(2).map(String::as_str).unwrap_or("");
                match ops::cloud::unmount(name) {
                    Ok(()) => println!("{}", serde_json::json!({ "ok": true })),
                    Err(e) => println!("{}", serde_json::json!({ "ok": false, "error": e.to_string() })),
                }
                return;
            }
            "--ssh-json" => {
                println!("{}", ops::ssh::list());
                return;
            }
            "--ssh-mount" => {
                let target = args.get(2).map(String::as_str).unwrap_or("");
                // A senha só vem pelo stdin (nunca por argumento) e só quando pedida
                let password = if args.iter().any(|a| a == "--password-stdin") {
                    match ops::ssh::read_password(std::io::stdin().lock()) {
                        Ok(p) => p,
                        Err(e) => {
                            println!("{}", serde_json::json!({ "ok": false, "kind": "Invalid", "error": e.to_string() }));
                            return;
                        }
                    }
                } else {
                    String::new()
                };
                match ops::ssh::mount(target, &password) {
                    Ok(p) => println!("{}", serde_json::json!({ "ok": true, "path": p })),
                    Err(e) => println!("{}", serde_json::json!({ "ok": false, "kind": e.kind, "error": e.message })),
                }
                return;
            }
            "--ssh-unmount" => {
                let target = args.get(2).map(String::as_str).unwrap_or("");
                match ops::ssh::unmount(target) {
                    Ok(()) => println!("{}", serde_json::json!({ "ok": true })),
                    Err(e) => println!("{}", serde_json::json!({ "ok": false, "error": e.to_string() })),
                }
                return;
            }
            "--ssh-forget" => {
                let target = args.get(2).map(String::as_str).unwrap_or("");
                match ops::ssh::forget(target) {
                    Ok(()) => println!("{}", serde_json::json!({ "ok": true })),
                    Err(e) => println!("{}", serde_json::json!({ "ok": false, "error": e.to_string() })),
                }
                return;
            }
            "--help" | "-h" => {
                println!("Kappa File Manager Core");
                println!("  --list-json <path> [--hidden]");
                println!("  --places-json");
                println!("  --resolve-json <path>");
                println!("  --autocomplete-json <partial>");
                println!("  --search-json <path> <query>");
                println!("  --open <path>");
                println!("  --delete <path>   (exclusão permanente)\n  --trash <path>");
                println!("  --mount-device <block_dev>");
                println!("  --cloud-json | --cloud-mount <remote> | --cloud-unmount <remote>");
                println!("  --ssh-json | --ssh-mount <user@host[:port]> [--password-stdin] | --ssh-unmount <alvo> | --ssh-forget <alvo>");
                println!("  --eject-device <block_dev>");
                println!("  --kde-share <dev_id> <path>");
                println!("  --kde-ping <dev_id>");
                println!("  --kde-ring <dev_id>");
                println!("  --kde-clipboard <dev_id>");
                println!("  --kde-mount <dev_id>");
                println!("  --gui (ou sem argumentos para abrir UI)");
                return;
            }
            "--gui" => {
                // Cai no lançamento padrão da GUI abaixo
            }
            _ => {}
        }
    }

    // Por padrão (ou com --gui), lança a interface Quickshell QML
    // Localiza o shell.qml: KAPPA_QML_DIR, instalação do sistema ou a árvore de desenvolvimento (target/<perfil>/../..)
    let exe = env::current_exe().ok();
    let mut candidates: Vec<PathBuf> = Vec::new();
    if let Ok(dir) = env::var("KAPPA_QML_DIR") {
        candidates.push(PathBuf::from(dir).join("shell.qml"));
    }
    candidates.push(PathBuf::from("/usr/share/kappa-file-manager/qml/shell.qml"));
    if let Some(root) = exe.as_deref().and_then(|p| p.ancestors().nth(3)) {
        candidates.push(root.join("qml/shell.qml"));
    }

    match candidates.into_iter().find(|p| p.exists()) {
        Some(qml_shell) => {
            println!("» Lançando Kappa File Manager UI via Quickshell: {}", qml_shell.display());
            let mut cmd = Command::new("quickshell");
            cmd.arg("-p").arg(&qml_shell);
            // Classe da janela (app_id): faz a dock e o launcher associarem a janela ao kappa-file-manager.desktop
            if env::var_os("QS_APP_ID").is_none() {
                cmd.env("QS_APP_ID", "kappa-file-manager");
            }
            if env::var_os("KAPPA_BACKEND").is_none() {
                if let Some(exe) = &exe {
                    cmd.env("KAPPA_BACKEND", exe);
                }
            }
            let mut child = cmd.spawn().expect("Falha ao executar o quickshell");
            let _ = child.wait();
        }
        None => eprintln!("Arquivo shell.qml não encontrado (defina KAPPA_QML_DIR)"),
    }
}
