import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import "Kappa/Ui/Singletons"
import "KindTable.js" as KindTable

Rectangle {
    id: app
    color: KappaTheme.paper
    radius: app.systemRadius
    clip: true
    border.width: 1
    border.color: KappaTheme.lineStrong
    focus: true
    Keys.onPressed: function(event) {
        app.handleKeyPress(event);
    }

    readonly property string homeDir: Quickshell.env("HOME") || "/"
    property string currentPath: Quickshell.env("KAPPA_START") || app.restoredPath() || app.homeDir
    property bool restoringPath: !Quickshell.env("KAPPA_START") && app.currentPath !== app.homeDir
    property var currentEntries: []
    property var folderEntries: []
    property var rawEntries: []
    property var placesList: []
    property var devicesList: []
    property var selectedItem: null
    property string errorMessage: ""
    property string viewMode: Quickshell.env("KAPPA_VIEW") || "list" // "list" | "grid" | "kde" | "mtp" | "dash"
    property var activeKdeDevice: null

    // Painel de Detalhes (Frame 155 - Kappa / Detalhes)
    property bool showDetails: false

    // Split View (Divisão em dois painéis lado a lado - F3)
    property bool isSplit: false
    property bool splitClosing: false
    property string rightPath: app.homeDir
    property var rightEntries: []
    property var folderRightEntries: []
    property var rightSelectedItem: null
    property real splitRatio: 0.5
    property string activePane: "left" // "left" | "right"

    // Seleção múltipla (Ctrl+clique alterna, Shift+clique seleciona intervalo)
    property var selectedPaths: []
    property var rightSelectedPaths: []
    property string selectionAnchor: ""
    property var pendingSelectPaths: Quickshell.env("KAPPA_SELECT") ? [Quickshell.env("KAPPA_SELECT")] : []
    property string pendingRenamePath: ""

    // Área de transferência / Clipboard (Ctrl+C, Ctrl+X, Ctrl+V)
    property var clipboardPaths: []
    property string clipboardAction: "" // "copy" | "cut"

    // Transferência em andamento (cartão de progresso)
    property string transferState: "idle" // "idle" | "running" | "paused" | "done" | "error"
    property string transferMode: "copy"
    property string transferName: ""
    property string transferDest: ""
    property string transferDestDir: ""
    property var transferSources: []
    property bool transferIsLocalTransfer: false
    property int transferIndex: 0
    property int transferItems: 0
    property real transferDone: 0
    property real transferTotal: 0
    property real transferSpeed: 0
    property real transferSeconds: 0
    property int transferSkipped: 0
    property bool transferCancelled: false
    readonly property real transferFraction: app.transferTotal > 0 ? Math.min(1, app.transferDone / app.transferTotal) : (app.transferState === "done" ? 1 : 0)

    readonly property var activeSelectedItem: (app.isSplit && app.activePane === "right") ? app.rightSelectedItem : app.selectedItem
    readonly property int activeSelectedCount: app.activePaths().length

    // Enquanto se edita o caminho, Ctrl+C/V/A valem para o TEXTO do campo, não para os arquivos
    readonly property bool anyPathEditing: (typeof toolbar !== "undefined" && toolbar && toolbar.isEditingPath)
        || (typeof paneAToolbar !== "undefined" && paneAToolbar && paneAToolbar.isEditingPath)
        || (typeof paneBToolbar !== "undefined" && paneBToolbar && paneBToolbar.isEditingPath)

    // Aviso curto na barra de status ("Localização copiada")
    property string statusNotice: ""
    Timer { id: noticeTimer; interval: 2200; onTriggered: app.statusNotice = "" }

    // Copia texto puro para a área de transferência e mostra o toast
    function copyText(text, message) {
        Quickshell.clipboardText = text;
        app.statusNotice = message;
        noticeTimer.restart();
    }

    // Copia a localização (caminho) dos itens selecionados; sem seleção, a da pasta atual
    function copyPath(item) {
        var targets = app.targetsFor(item);
        var paths = targets.length > 0
            ? targets.map(function(t) { return t.path; })
            : [(app.isSplit && app.activePane === "right") ? app.rightPath : app.currentPath];
        app.copyText(paths.join("\n"), paths.length > 1
            ? (app.isPt ? paths.length + " localizações copiadas" : paths.length + " locations copied")
            : (app.isPt ? "Localização copiada" : "Location copied"));
    }

    // Modal de confirmação de exclusão (Delete / Shift+Delete)
    property bool showDeleteModal: false

    // Diálogo de Aparência (tema próprio do Kappa)
    property bool showAppearance: false

    function openAppearance() {
        app.showAppearance = true;
        appearanceDialog.open();
    }

    // Atalhos de edição ficam desligados enquanto um campo de texto ou modal tem o foco
    readonly property bool anySearchFocused: (!!titlebar && titlebar.isSearchFocused)
        || (!!paneASearch && paneASearch.isSearchFocused)
        || (!!paneBSearch && paneBSearch.isSearchFocused)
    readonly property bool shortcutsEnabled: !app.anySearchFocused && !app.showRenameModal && !app.showConnectModal && !app.showOpenWithModal && !app.showDropModal && !app.showDeleteModal && !app.showConflictModal && !app.showAppearance && !app.showConfirmModal && !app.showQuickPreview && !app.showBatchRenameModal && !app.anyPathEditing && app.viewMode !== "trash"

    // Exibição de Arquivos Ocultos (Ctrl+H)
    property bool showHidden: false

    // Modal de Renomeação (F2)
    property bool showRenameModal: false
    property bool showConnectModal: false
    property bool showOpenWithModal: false
    property var openWithTarget: null
    property var renameTargetItem: null

    // Ordenação e Agrupamento (Nós 51, 2707, 2866, 2710 do Figcraft)
    property string sortField: "name" // "name" | "type" | "modified" | "size"
    property string sortDirection: "asc" // "asc" | "desc"
    property bool groupByType: false

    // Split View: o painel direito tem visualização, ordenação e busca próprias.
    // As propriedades sem prefixo valem para o painel esquerdo (e para a visão única).
    property string rightViewMode: "list"
    property string rightSortField: "name"
    property string rightSortDirection: "asc"
    property bool rightGroupByType: false
    property string sortMenuPane: "left"

    readonly property string focusedPane: (app.isSplit && app.activePane === "right") ? "right" : "left"
    readonly property string focusedViewMode: app.focusedPane === "right" ? app.rightViewMode : app.viewMode

    readonly property bool isPt: I18n.lang.startsWith("pt")

    // Modo seletor (portal FileChooser): o serviço abre o Kappa com KAPPA_PICKER (JSON) e KAPPA_PICKER_TOKEN
    readonly property var picker: (function() {
        try { return JSON.parse(Quickshell.env("KAPPA_PICKER") || "null"); } catch (e) { return null; }
    })()
    readonly property bool pickerMode: app.picker !== null && typeof app.picker === "object" && ["open", "save", "dir"].indexOf(app.picker.mode) !== -1
    readonly property string pickerKind: app.pickerMode ? app.picker.mode : "open"
    readonly property string pickerToken: Quickshell.env("KAPPA_PICKER_TOKEN") || ""
    readonly property var pickerFilters: (app.pickerMode && Array.isArray(app.picker.filters)) ? app.picker.filters : []
    property int pickerFilterIndex: (app.pickerMode && typeof app.picker.current_filter === "number") ? app.picker.current_filter : 0
    readonly property string pickerCurrentName: (app.pickerMode && typeof app.picker.current_name === "string") ? app.picker.current_name : ""
    readonly property string pickerAcceptText: {
        var custom = (app.pickerMode && typeof app.picker.accept_label === "string") ? app.picker.accept_label : "";
        if (custom !== "") return custom;
        if (app.pickerKind === "save") return app.isPt ? "Salvar" : "Save";
        if (app.pickerKind === "dir") return app.isPt ? "Escolher pasta" : "Choose folder";
        return app.isPt ? "Abrir" : "Open";
    }
    property string pickerOverwritePath: ""

    function pickerPlate() {
        return (app.isPt ? "SELETOR // " : "PICKER // ") + (app.picker.title || "");
    }
    function pickerFolder() {
        return (app.isSplit && app.activePane === "right") ? app.rightPath : app.currentPath;
    }
    function pickerRawEntries() {
        return (app.isSplit && app.activePane === "right") ? app.folderRightEntries : app.folderEntries;
    }
    // Nome de arquivo: sem "/", controle, "."/".." e até 255 bytes UTF-8 (o backend revalida)
    function pickerNameOk(n) {
        if (n === "" || n === "." || n === ".." || n.indexOf("/") !== -1 || /[\u0000-\u001f\u007f]/.test(n)) return false;
        try { return unescape(encodeURIComponent(n)).length <= 255; } catch (e) { return false; }
    }
    function pickerJoin(dir, name) {
        if (!app.pickerNameOk(name)) return "";
        return (dir === "/" ? "" : dir) + "/" + name;
    }
    function pickerListingBusy() { return listProc.running || rightListProc.running; }
    function pickerSetFilter(index) {
        app.pickerFilterIndex = index;
        app.filterAndDisplayEntries("left");
        if (app.isSplit) app.filterAndDisplayEntries("right");
    }
    // Filtro do seletor: pastas sempre passam; no modo pasta, arquivos somem
    function pickerMatches(item) {
        if (!app.pickerMode) return true;
        if (item.is_symlink) return false;
        if (item.is_dir) return true;
        if (app.pickerKind === "dir") return false;
        var f = app.pickerFilters[app.pickerFilterIndex];
        if (!f) return true;
        var pats = Array.isArray(f.patterns) ? f.patterns : [];
        var mimes = Array.isArray(f.mimes) ? f.mimes : [];
        if (pats.length === 0 && mimes.length === 0) return true;
        for (var i = 0; i < pats.length; i++) {
            if (app.pickerPatternMatch(pats[i], item.name)) return true;
        }
        var mt = item.mime_type || "";
        for (var j = 0; j < mimes.length; j++) {
            var m = mimes[j];
            if (typeof m !== "string" || m === "") continue;
            if (m.slice(-2) === "/*") { if (mt.indexOf(m.slice(0, -1)) === 0) return true; }
            else if (mt === m) return true;
        }
        return false;
    }
    // Filtros do portal são SEMPRE glob, nunca o prefixo re: do app que pediu.
    // Sem * ou ?, o padrão é o nome exato (sem ramo de regex, então sem ReDoS).
    function pickerGlob(pat) {
        var stars = 0;
        var src = "";
        for (var i = 0; i < pat.length; i++) {
            var c = pat[i];
            if (c === "*") { if (src.slice(-2) !== ".*") { src += ".*"; stars++; } }
            else if (c === "?") src += ".";
            else src += c.replace(/[.*+?^${}()|[\]\\\/-]/g, "\\$&");
        }
        if (stars > 8) return null;
        return new RegExp("^" + src + "$", "i");
    }
    function pickerPatternMatch(pat, name) {
        if (typeof pat !== "string" || pat === "" || pat.length > 255) return false;
        if (pat.indexOf("*") === -1 && pat.indexOf("?") === -1) return pat.toLowerCase() === (name || "").toLowerCase();
        var re = app.pickerGlob(pat);
        return re !== null && re.test(name || "");
    }
    function pickerSelectedItems() {
        var sel = app.activePaths();
        return app.activeEntries().filter(function(e) { return sel.indexOf(e.path) !== -1 && app.pickerMatches(e); });
    }
    function pickerCanAccept() {
        if (!app.pickerMode || app.dedicatedView) return false;
        if (app.pickerKind === "save") return true;
        if (app.pickerKind === "dir") {
            return app.picker.multiple === true || app.pickerSelectedItems().filter(function(e) { return e.is_dir; }).length <= 1;
        }
        var files = app.pickerSelectedItems().filter(function(e) { return !e.is_dir; });
        return files.length >= 1 && (app.picker.multiple === true || files.length === 1);
    }
    function pickerHint() {
        if (!app.pickerMode || app.pickerKind === "save") return "";
        if (app.pickerKind === "dir") {
            var dirs = app.pickerSelectedItems();
            return dirs.length === 1 ? dirs[0].name : (app.isPt ? "Pasta atual: " : "Current folder: ") + ((app.isSplit && app.activePane === "right") ? app.rightFolderName : app.currentFolderName);
        }
        var n = app.pickerSelectedItems().filter(function(e) { return !e.is_dir; }).length;
        return n === 0 ? (app.isPt ? "Nenhum arquivo selecionado" : "No file selected") : (n + (app.isPt ? " selecionado(s)" : " selected"));
    }
    function pickerAccept(name) {
        if (!app.pickerMode || app.dedicatedView || pickerReplyProc.running || pickerProbeProc.running) return;        if (app.pickerListingBusy()) {
            app.statusNotice = app.isPt ? "Aguarde a pasta terminar de carregar." : "Wait for the folder to finish loading.";
            return;
        }
        var paths = [];
        if (app.pickerKind === "open") {
            if (!app.pickerCanAccept()) return;
            paths = app.pickerSelectedItems().filter(function(e) { return !e.is_dir; }).map(function(e) { return e.path; });
        } else if (app.pickerKind === "dir") {
            var dirs = app.pickerSelectedItems().filter(function(e) { return e.is_dir; });
            paths = dirs.length > 0 ? dirs.map(function(e) { return e.path; }) : [app.pickerFolder()];
        } else {
            var target = app.pickerJoin(app.pickerFolder(), name);
            if (target === "") return;
            var raw = app.pickerRawEntries();
            for (var i = 0; i < raw.length; i++) {
                if (raw[i].name === name && raw[i].is_dir) {
                    app.statusNotice = app.isPt ? "Já existe uma pasta com este nome." : "A folder with this name already exists.";
                    return;
                }
            }
            // A decisão vem do disco (--props-json), não da listagem: ocultos, filtro ou pasta carregando não mudam o resultado
            app.pickerProbeTarget = target;
            pickerProbeProc.command = [app.backendBin, "--props-json", target];
            pickerProbeProc.running = true;
            return;
        }
        if (paths.length > 0) app.pickerReply(paths);
    }
    function pickerAskOverwrite(path, name) {
        app.pickerOverwritePath = path;
        confirmModal.kicker = app.isPt ? "SUBSTITUIR_" : "REPLACE_";
        confirmModal.title = app.isPt ? "Substituir " + name + "?" : "Replace " + name + "?";
        confirmModal.message = app.isPt ? "Já existe um arquivo com este nome nesta pasta. Substituir o arquivo existente?" : "A file with this name already exists in this folder. Replace the existing file?";
        confirmModal.detail = path;
        confirmModal.confirmLabel = app.isPt ? "Substituir" : "Replace";
        app.showConfirmModal = true;
        confirmModal.open();
    }
    function pickerConfirmOverwrite() {
        var p = app.pickerOverwritePath;
        app.pickerOverwritePath = "";
        confirmModal.close();
        app.showConfirmModal = false;
        app.pickerReply([p]);
    }
    function pickerReply(paths) {
        if (pickerReplyProc.running) return;
        pickerReplyProc.command = [app.backendBin, "--picker-reply", app.pickerToken, "--filter", String(app.pickerFilterIndex)].concat(paths);
        pickerReplyProc.running = true;
    }
    function pickerCancel() {
        if (!app.pickerMode || pickerReplyProc.running) return;
        pickerReplyProc.command = [app.backendBin, "--picker-reply", app.pickerToken, "--cancel"];
        pickerReplyProc.running = true;
    }
    // Veredito do disco para salvar: existe e é arquivo -> confirmar; não existe (ENOENT) -> responder; outro caso -> recusar
    property string pickerProbeTarget: ""
    function pickerProbeDone(text) {
        var target = app.pickerProbeTarget;
        app.pickerProbeTarget = "";
        var d = null;
        try { d = JSON.parse(text); } catch (e) { d = null; }
        if (!d || target === "") {
            app.statusNotice = app.isPt ? "Não foi possível verificar o destino." : "Could not check the destination.";
            return;
        }
        if (d.ok === true) {
            if (d.is_symlink) {
                app.statusNotice = app.isPt ? "Não substituo um link." : "I won't replace a link.";
                return;
            }
            app.pickerAskOverwrite(target, target.slice(target.lastIndexOf("/") + 1));
            return;
        }
        if (typeof d.error === "string" && d.error.indexOf("No such file") !== -1) {
            app.pickerReply([target]);
            return;
        }
        app.statusNotice = app.isPt ? "Não foi possível verificar o destino." : "Could not check the destination.";
    }
    Process {
        id: pickerProbeProc
        stdout: StdioCollector {
            onStreamFinished: app.pickerProbeDone(this.text)
        }
    }

    // Resposta enviada: a janela fecha sozinha (o serviço lê o arquivo do token)
    Process {
        id: pickerReplyProc
        onExited: Qt.quit()
    }

    FileView {
        id: shellConfigView
        path: (Quickshell.env("XDG_CONFIG_HOME") || (Quickshell.env("HOME") + "/.config")) + "/ryoku/shell.json"
        blockLoading: true
        watchChanges: true
        printErrors: false
    }

    // Raio de borda dinâmico configurado no Ryoku (shell.json radius_widget ou Tokens.radius)
    readonly property int systemRadius: {
        try {
            var txt = shellConfigView.text();
            if (txt && txt.length > 0) {
                var cfg = JSON.parse(txt);
                if (cfg && cfg.theme && cfg.theme.attributes && cfg.theme.attributes.sizing && typeof cfg.theme.attributes.sizing.radius_widget === "number") {
                    return Tokens.px(cfg.theme.attributes.sizing.radius_widget);
                }
            }
        } catch(e) {}
        return Tokens.radius;
    }

    // Última pasta aberta: ~/.config/kappa/state.json {"last_path": "/..."}.
    // Só guarda a pasta atual (sem histórico). KAPPA_START desliga restaurar e gravar.
    readonly property string stateDir: (Quickshell.env("XDG_CONFIG_HOME") || (app.homeDir + "/.config")) + "/kappa"
    FileView {
        id: stateFile
        path: app.stateDir + "/state.json"
        blockLoading: true
        printErrors: false
    }
    Process {
        id: stateMkdirProc
        command: ["mkdir", "-p", "-m", "700", app.stateDir]
    }
    function restoredPath() {
        if (Quickshell.env("KAPPA_START")) return "";
        try {
            var p = JSON.parse(stateFile.text()).last_path;
            // Só caminho absoluto simples; o backend ainda valida ao listar
            if (typeof p === "string" && p.length > 0 && p.length < 4096 && p.charAt(0) === "/" && !/[\u0000-\u001f\u007f]/.test(p))
                return p;
        } catch (e) {}
        return "";
    }
    function saveLastPath(path) {
        if (Quickshell.env("KAPPA_START")) return;
        stateMkdirProc.running = true;
        stateFile.setText(JSON.stringify({ last_path: path }) + "\n");
    }

    // Atalhos fixados em Lugares (arrastando pastas do Kappa para a barra lateral).
    // ~/.config/kappa/places.json {"pins":[{"path","label","kanji"}]}. Só aceita arrasto interno:
    // quem define a origem é o próprio FileList (draggingFolders), nunca o conteúdo de um drop externo.
    readonly property var pinKanji: ["河","山","川","海","森","林","空","星","月","日","火","水","木","金","土","風","雲","花","桜","竜","虎","鳥","魚","道","門","光","影","夢","和","心","力","石","雪","雨","鶴","狐","波","岩","谷","島"]
    readonly property int maxPins: 32
    property var draggingFolders: []
    property int draggingCount: 0
    property var draggingPaths: []

    // Soltar arquivos do Kappa numa pasta: confirma copiar ou mover (o conteúdo do drop nunca é usado)
    property bool showDropModal: false
    property var dropPaths: []
    property string dropDest: ""
    function parentOf(p) { var i = p.lastIndexOf("/"); return i <= 0 ? "/" : p.substring(0, i); }
    function canDropOn(dest) {
        var src = app.draggingPaths;
        if (!dest || dest.charAt(0) !== "/" || !src || src.length === 0) return false;
        var allHere = true;
        for (var i = 0; i < src.length; i++) {
            // Nada de soltar uma pasta nela mesma ou dentro de si
            if (dest === src[i] || dest.indexOf(src[i] + "/") === 0) return false;
            if (app.parentOf(src[i]) !== dest) allHere = false;
        }
        return !allHere;
    }
    // Arrasto vindo de OUTRA janela do Kappa (outro processo): só com o mime próprio do Kappa e só URIs file://
    // absolutas. Os caminhos valem apenas enquanto o ponteiro está sobre um destino; o backend valida tudo de novo.
    property bool externalDrag: false
    function adoptDrag(drag) {
        if (!drag || (app.draggingPaths.length > 0 && !app.externalDrag)) return;
        var fmts = drag.formats || [];
        var ok = false;
        for (var i = 0; i < fmts.length; i++) if (fmts[i] === "application/x-kappa-paths") ok = true;
        if (!ok) return;
        var urls = drag.urls || [];
        var lines = [];
        for (var j = 0; j < urls.length && j < 4096; j++) lines.push(urls[j].toString());
        var paths = KappaSafe.pathsFromClipboard(lines.join("\n"));
        if (paths.length !== urls.length) paths = [];
        app.draggingPaths = paths;
        app.externalDrag = paths.length > 0;
    }
    function releaseDrag() {
        if (!app.externalDrag) return;
        app.externalDrag = false;
        app.draggingPaths = [];
    }
    function requestDrop(paths, destDir) {
        if (!paths || paths.length === 0 || !destDir) return;
        if (app.transferState === "running" || app.transferState === "paused") {
            app.notify(app.isPt ? "Já há uma transferência em andamento" : "A transfer is already running");
            return;
        }
        app.dropPaths = paths;
        app.dropDest = destDir;
        app.showDropModal = true;
        dropModal.open();
    }
    function closeDropModal() {
        app.showDropModal = false;
        app.dropPaths = [];
        app.dropDest = "";
        app.forceActiveFocus();
    }
    function confirmDrop(mode) {
        var paths = app.dropPaths;
        var dest = app.dropDest;
        app.closeDropModal();
        if (paths.length > 0 && dest !== "") app.startTransfer(mode, paths, dest);
    }
    // Prévia rápida (Espaço): modal próprio trata as teclas; shortcutsEnabled desliga enquanto aberta
    property bool showQuickPreview: false
    function openQuickPreview(item) {
        if (!item || app.mtpActive || app.viewMode === "trash") return;
        app.showQuickPreview = true;
        quickPreview.open(item);
    }
    function closeQuickPreview() {
        app.showQuickPreview = false;
        if (quickPreview.visible) quickPreview.visible = false;
        app.forceActiveFocus();
    }
    function previewStep(dir) {
        var list = app.activeEntries();
        if (!list || list.length === 0) return;
        var idx = quickPreview.item ? app.indexOfPath(list, quickPreview.item.path) : -1;
        var next = idx < 0 ? 0 : Math.max(0, Math.min(list.length - 1, idx + dir));
        app.setSelection(app.focusedPane, [list[next].path], list[next]);
        app.selectionAnchor = list[next].path;
        quickPreview.item = list[next];
    }
    property var pinnedPlaces: app.loadPins()
    FileView {
        id: pinsFile
        path: app.stateDir + "/places.json"
        blockLoading: true
        printErrors: false
    }
    function loadPins() {
        var out = [];
        try {
            var pins = JSON.parse(pinsFile.text()).pins;
            for (var i = 0; i < pins.length && out.length < app.maxPins; i++) {
                var q = pins[i];
                if (typeof q.path !== "string" || q.path.charAt(0) !== "/" || q.path.length > 4096 || /[\u0000-\u001f\u007f]/.test(q.path)) continue;
                if (app.pinKanji.indexOf(q.kanji) < 0) continue;
                out.push({ path: q.path, label: typeof q.label === "string" ? q.label.substring(0, 120) : q.path, kanji: q.kanji });
            }
        } catch (e) {}
        return out;
    }
    function savePins() {
        stateMkdirProc.running = true;
        pinsFile.setText(JSON.stringify({ pins: app.pinnedPlaces }, null, 2) + "\n");
    }
    function pinPlaces(paths) {
        var pins = app.pinnedPlaces.slice();
        var added = 0;
        for (var i = 0; i < paths.length; i++) {
            var path = paths[i];
            if (pins.length >= app.maxPins) break;
            var dup = pins.some(function(x) { return x.path === path; })
                || app.placesList.some(function(x) { return x.path === path; });
            if (dup) continue;
            // Kanji aleatório, evitando repetir os que já estão em uso enquanto houver sobra
            var used = pins.map(function(x) { return x.kanji; });
            var free = app.pinKanji.filter(function(k) { return used.indexOf(k) < 0; });
            var pool = free.length > 0 ? free : app.pinKanji;
            var parts = path.split("/").filter(function(x) { return x.length > 0; });
            pins.push({ path: path, label: parts.length > 0 ? parts[parts.length - 1] : "/", kanji: pool[Math.floor(Math.random() * pool.length)] });
            added++;
        }
        if (added === 0) return;
        app.pinnedPlaces = pins;
        app.savePins();
        app.statusNotice = app.isPt ? "Atalho criado em Lugares" : "Shortcut added to Places";
        noticeTimer.restart();
    }
    function unpinPlace(path) {
        app.pinnedPlaces = app.pinnedPlaces.filter(function(x) { return x.path !== path; });
        app.savePins();
    }

    // Gerenciador de Abas (inicia com 1 aba, e a barra só surge com > 1 aba)
    property var tabs: [
        { id: 0, title: "Home", path: app.currentPath }
    ]
    property int activeTabIndex: 0

    // Estado da Busca
    property bool isSearching: false
    property string activeSearchQuery: ""
    property string activeCategoryFilter: "all"
    property string searchScope: "folder"
    property var categoryCounts: ({ all: 0, audio: 0, image: 0, doc: 0, folder: 0, code: 0 })
    property var rightRawEntries: []
    property bool rightIsSearching: false
    property string rightSearchQuery: ""
    property string rightCategoryFilter: "all"
    property string rightSearchScope: "folder"
    property var rightCategoryCounts: ({ all: 0, audio: 0, image: 0, doc: 0, folder: 0, code: 0 })

    // Nome da pasta atual formatado para título
    readonly property string currentFolderName: {
        if (app.viewMode === "kde" && app.activeKdeDevice) {
            return app.activeKdeDevice.label;
        }
        if (!app.currentPath || app.currentPath === "/") {
            return app.isPt ? "Sistema" : "System";
        }
        var parts = app.currentPath.split("/").filter(function(s) { return s.length > 0; });
        return parts.length > 0 ? parts[parts.length - 1] : "Home";
    }

    readonly property string rightFolderName: {
        if (!app.rightPath || app.rightPath === "/") {
            return app.isPt ? "Sistema" : "System";
        }
        var parts = app.rightPath.split("/").filter(function(s) { return s.length > 0; });
        return parts.length > 0 ? parts[parts.length - 1] : "Home";
    }

    // Placa brutalista dinâmica do cabeçalho
    readonly property string activePlateName: {
        var right = app.focusedPane === "right";
        if (right ? app.rightGroupByType : app.groupByType) return app.isPt ? "07 // TIPOS" : "07 // TYPES";
        if (app.showDetails) return app.isPt ? "02 // DETALHES" : "02 // DETAILS";
        if (app.viewMode === "dash") return app.isPt ? "00 // PAINEL" : "00 // DASHBOARD";
        if (app.viewMode === "kde") return "04 // KDE CONNECT";
        if (app.viewMode === "trash") return app.isPt ? "08 // LIXEIRA" : "08 // TRASH";
        if (right ? app.rightIsSearching : app.isSearching) return app.isPt ? "08 // BUSCA" : "08 // SEARCH";
        if (app.focusedViewMode === "grid") return app.isPt ? "05 // GRADE" : "05 // GRID";
        return app.isPt ? "01 // ARQUIVOS" : "01 // FILES";
    }

    // Binário do backend: KAPPA_BACKEND (definido pelo launcher instalado) ou, em desenvolvimento, target/debug ao lado de qml/
    readonly property string backendBin: Quickshell.env("KAPPA_BACKEND") || (Quickshell.shellDir + "/../target/debug/kappa-file-manager")

    // Processo para listar arquivos (Painel Principal)
    Process {
        id: listProc
        stdout: StdioCollector {
            onStreamFinished: {
                var raw = (this.text || "").trim();
                if (raw === "") return;
                try {
                    var data = JSON.parse(raw);
                    if (data.ok) {
                        app.currentPath = data.path;
                        app.restoringPath = false;
                        app.saveLastPath(data.path);
                        app.folderEntries = data.entries || [];
                        app.rawEntries = (data.entries || []).slice();
                        app.filterAndDisplayEntries("left");
                        app.selectedItem = null;
                        app.selectedPaths = [];
                        app.errorMessage = data.truncated
                            ? (app.isPt ? "Pasta muito grande: mostrando só os primeiros 200.000 itens" : "Very large folder: showing only the first 200,000 items")
                            : "";
                        app.forceActiveFocus();
                        app.applyPendingSelection("left");

                        // Atualiza o título da aba atual
                        var parts = data.path.split("/").filter(function(s) { return s.length > 0; });
                        var tabTitle = parts.length > 0 ? parts[parts.length - 1] : (app.isPt ? "Sistema" : "System");
                        var updated = [];
                        for (var i = 0; i < app.tabs.length; i++) {
                            if (i === app.activeTabIndex) {
                                updated.push({ id: app.tabs[i].id, title: tabTitle, path: data.path });
                            } else {
                                updated.push(app.tabs[i]);
                            }
                        }
                        app.tabs = updated;
                    } else if (app.restoringPath) {
                        // Última pasta sumiu ou ficou inacessível: volta para a home sem alarde
                        app.restoringPath = false;
                        app.loadFolder(app.homeDir);
                    } else {
                        app.errorMessage = data.error || (app.isPt ? "Erro ao acessar caminho" : "Error accessing path");
                    }
                } catch (e) {
                    console.error("Falha ao parsear listagem:", e);
                }
            }
        }
    }

    // Processo para listar arquivos (Painel Direito do Split View)
    Process {
        id: rightListProc
        stdout: StdioCollector {
            onStreamFinished: {
                var raw = (this.text || "").trim();
                if (raw === "") return;
                try {
                    var data = JSON.parse(raw);
                    if (data.ok) {
                        app.rightPath = data.path;
                        app.folderRightEntries = data.entries || [];
                        app.rightRawEntries = (data.entries || []).slice();
                        app.filterAndDisplayEntries("right");
                        app.rightSelectedItem = null;
                        app.rightSelectedPaths = [];
                        app.forceActiveFocus();
                        app.applyPendingSelection("right");
                    }
                } catch (e) {
                    console.error("Falha ao parsear listagem direita:", e);
                }
            }
        }
    }

    // Processo para carregar lugares e dispositivos
    Process {
        id: placesProc
        command: [app.backendBin, "--places-json"]
        stdout: StdioCollector {
            onStreamFinished: {
                var raw = (this.text || "").trim();
                if (raw === "") return;
                try {
                    var data = JSON.parse(raw);
                    if (data.ok) {
                        app.placesList = data.places || [];
                        app.devicesList = data.devices || [];
                    }
                } catch (e) {
                    console.error("Falha ao parsear lugares:", e);
                }
            }
        }
    }

    // Lista completa de celulares MTP (abre sessão no aparelho, por isso só roda quando o ping detecta mudança)
    Process {
        id: mtpProc
        command: [app.backendBin, "--mtp-json"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    var data = JSON.parse(this.text);
                    // Aparelho em uso por navegação ou cópia: mantém a lista atual
                    if (data.busy) return;
                    app.mtpApplyList(data.ok ? (data.devices || []) : []);
                } catch (e) {
                    // resposta ruim: mantém a lista atual em vez de esconder o celular
                }
            }
        }
    }

    // Ping: só enumera o USB, sem abrir sessão. É o que roda a cada poucos segundos.
    Process {
        id: mtpCleanProc
        command: [app.backendBin, "--mtp-clean"]
        running: true
    }

    Process {
        id: mtpPingProc
        command: [app.backendBin, "--mtp-ping"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    var data = JSON.parse(this.text);
                    if (!data.ok) return;
                    app.mtpOnPing((data.devices || []).map(function(d) { return d.id; }).sort().join(","));
                } catch (e) {}
            }
        }
    }

    Timer {
        id: mtpRetryTimer
        interval: 1200
        onTriggered: if (!mtpBrowseProc.running && app.viewMode === "mtp") mtpBrowseProc.running = true
    }

    // Aparelho que não responde (sessão MTP nunca abre): desiste em vez de carregar para sempre
    property bool mtpTimedOut: false
    Timer {
        id: mtpBrowseWatchdog
        interval: 25000
        running: mtpBrowseProc.running && app.viewMode === "mtp"
        onTriggered: {
            app.mtpTimedOut = true;
            mtpRetryTimer.stop();
            mtpBrowseProc.running = false;
            app.mtpBrowseItems = [];
            app.mtpStatus = app.isPt
                ? "O aparelho não respondeu. Desbloqueie a tela, escolha Transferência de arquivos (MTP), reconecte o cabo e tente de novo."
                : "The device did not respond. Unlock the screen, pick File transfer (MTP), reconnect the cable and try again.";
        }
    }

    Process {
        id: mtpBrowseProc
        onRunningChanged: if (running) app.mtpTimedOut = false
        stdout: StdioCollector {
            onStreamFinished: {
                if (app.mtpTimedOut) return;
                var raw = (this.text || "").trim();
                if (raw === "") return;
                try {
                    var data = JSON.parse(raw);
                    if (!data.ok) {
                        // Falhas passageiras (aparelho ocupado, listagem recusada): tenta de novo antes de desistir
                        var transient = ["device_busy", "busy", "list_failed", "device_not_found"].indexOf(data.kind) !== -1;
                        if (transient && app.mtpRetries < 3) {
                            app.mtpRetries++;
                            app.mtpStatus = app.isPt ? "Tentando de novo…" : "Retrying…";
                            mtpRetryTimer.restart();
                            return;
                        }
                        app.mtpBrowseItems = [];
                        app.mtpStatus = app.mtpErrorText(data.kind);
                        return;
                    }
                    app.mtpRetries = 0;
                    if (app.mtpPendingRename !== "") {
                        var fresh = app.mtpPendingRename;
                        app.mtpPendingRename = "";
                        Qt.callLater(function() { app.mtpSelected = [fresh]; app.startMtpRename(); });
                    }
                    var list = data.items || [];
                    if (data.kind === "storages") {
                        app.mtpBrowseItems = list.map(function(s) {
                            return { id: s.storage_id, name: s.name, is_folder: true, size: s.free, capacity: s.capacity, free: s.free, modified: 0, storage: true };
                        });
                    } else {
                        app.mtpBrowseItems = list;
                    }
                    app.mtpStatus = list.length === 0 ? (app.isPt ? "Vazio" : "Empty") : "";
                } catch (e) {
                    app.mtpBrowseItems = [];
                    app.mtpStatus = app.isPt ? "Resposta inválida do aparelho." : "Invalid response from the device.";
                }
            }
        }
    }

    Timer {
        id: mtpAutoRefresh
        interval: 5000
        repeat: true
        running: true
        onTriggered: app.pingMtp()
    }

    // Monitoramento reativo em tempo real de dispositivos conectados / montagens
    Timer {
        id: placesAutoRefresh
        interval: 2000
        repeat: true
        running: true
        onTriggered: {
            if (!placesProc.running) {
                placesProc.running = true;
            }
        }
    }

    FileView {
        id: mountsWatcher
        path: "/proc/mounts"
        blockLoading: true
        watchChanges: true
        onFileChanged: {
            if (!placesProc.running) {
                placesProc.running = true;
            }
        }
    }

    // Processos de busca inline (um por painel)
    Process {
        id: searchProc
        stdout: StdioCollector {
            onStreamFinished: app.applySearchResults("left", this.text)
        }
    }
    Process {
        id: rightSearchProc
        stdout: StdioCollector {
            onStreamFinished: app.applySearchResults("right", this.text)
        }
    }

    function applySearchResults(pane, text) {
        var right = pane === "right";
        // Resultado atrasado de uma busca já limpa é descartado
        if ((right ? app.rightSearchQuery : app.activeSearchQuery) === "") return;
        try {
            var data = JSON.parse(text);
            if (!data.ok) return;
            var found = [];
            for (var i = 0; i < data.results.length; i++) found.push(data.results[i].entry);
            if (right) app.rightRawEntries = found; else app.rawEntries = found;
            app.filterAndDisplayEntries(pane);
        } catch (e) {
            console.error("Falha ao parsear busca:", e);
        }
    }

    // Processos de ações
    Process {
        id: actionProc
        onExited: {
            if (app.isSplit && app.activePane === "right") {
                app.loadRightFolder(app.rightPath);
            } else {
                app.loadFolder(app.currentPath);
            }
        }
    }

    // Processo de montagem de dispositivo removível (udisksctl)
    Process {
        id: mountProc
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    var data = JSON.parse(this.text);
                    if (data.ok && data.path) {
                        placesProc.running = true;
                        if (app.isSplit && app.activePane === "right") {
                            app.loadRightFolder(data.path);
                        } else {
                            app.loadFolder(data.path);
                        }
                    }
                } catch (e) {
                    console.error("Falha ao montar dispositivo:", e);
                }
            }
        }
    }

    // Processo de ejeção de dispositivo removível
    Process {
        id: ejectProc
        onExited: placesProc.running = true
    }

    // Nuvem via rclone (Google Drive / OneDrive): o Kappa só lê os remotes e monta com escrita (cache em RAM).
    // Login e tokens ficam com o rclone (`rclone config`); o Kappa nunca abre o rclone.conf.
    property var cloudList: []
    // Celulares em modo MTP (--mtp-json, libmtp). Consulta lenta: só a cada 10 s e ao abrir
    property var mtpList: []
    function refreshMtp() { if (!mtpProc.running) mtpProc.running = true; }
    // Navegação MTP (--mtp-browse): storages e pastas, somente leitura
    property string mtpDevice: ""
    property string mtpDeviceName: ""
    property var mtpStack: []
    property var mtpBrowseItems: []
    property string mtpStatus: ""
    property bool mtpGrid: false
    property int mtpRetries: 0
    property string mtpDeviceVid: ""
    property string mtpDevicePid: ""
    property string mtpKnownIds: ""
    property string mtpLastPingIds: "?"
    property double mtpLastListAt: 0
    // Seleção (nomes na pasta atual) e área de transferência do celular: { device, storage, paths: [relativos], action }
    property var mtpSelected: []
    property var mtpClip: null
    readonly property bool dedicatedView: viewMode === "kde" || viewMode === "mtp" || viewMode === "dash" || viewMode === "trash"
    // O painel em foco mostra o celular (tela cheia ou Painel A do split)
    readonly property bool mtpActive: viewMode === "mtp" && (!isSplit || activePane === "left")

    function pingMtp() {
        // Navegando ou copiando: o aparelho já está em uso, não consulta o USB por cima
        if (mtpBrowseProc.running || mtpDeleteProc.running || app.mtpBusy()) return;
        if (!mtpPingProc.running) mtpPingProc.running = true;
    }
    function mtpOnPing(ids) {
        var changed = ids !== app.mtpLastPingIds;
        app.mtpLastPingIds = ids;
        var transferring = app.transferState === "running" || app.transferState === "paused";
        if (ids === "") {
            // Cabo solto ou celular desligado: some da Sidebar e a tela avisa
            if (app.mtpList.length > 0) app.mtpList = [];
            app.mtpKnownIds = "";
            if (app.viewMode === "mtp" && !transferring) {
                app.mtpBrowseItems = [];
                app.mtpStatus = app.isPt ? "Celular desconectado. Reconecte o cabo; a tela volta sozinha." : "Phone disconnected. Plug it back in; this view recovers by itself.";
            }
            return;
        }
        if (ids === app.mtpKnownIds || transferring) return;
        // --mtp-json lê apenas descritores USB/sysfs (sem abrir sessão MTP nem resetar o aparelho).
        // Quando o ID no barramento muda (ex.: usuário trocou para Transferência de arquivos), atualiza na hora.
        if (changed || Date.now() - app.mtpLastListAt > 15000) {
            app.mtpLastListAt = Date.now();
            app.refreshMtp();
        }
    }
    function mtpApplyList(devices) {
        var wasEmpty = app.mtpList.length === 0;
        // Só troca a lista se mudou: reatribuir recria os itens da Sidebar e eles "piscam"
        if (JSON.stringify(devices) !== JSON.stringify(app.mtpList)) app.mtpList = devices;
        app.mtpKnownIds = devices.map(function(d) { return d.id; }).sort().join(",");
        if (app.viewMode !== "mtp" || devices.length === 0) return;
        for (var i = 0; i < devices.length; i++) {
            if (devices[i].id === app.mtpDevice) {
                if (wasEmpty && app.mtpBrowseItems.length === 0 && !mtpBrowseProc.running) {
                    app.mtpRetries = 0;
                    app.loadMtpLevel(false);
                }
                return;
            }
        }
        // O número do aparelho no USB muda ao reconectar ou trocar para MTP: reata ao mesmo modelo e recarrega
        for (var j = 0; j < devices.length; j++) {
            if (devices[j].vendor_id === app.mtpDeviceVid && devices[j].product_id === app.mtpDevicePid) {
                app.mtpDevice = devices[j].id;
                app.notify(app.isPt ? "Celular reconectado." : "Phone reconnected.");
                app.mtpRetries = 0;
                app.loadMtpLevel(app.mtpBrowseItems.length > 0);
                return;
            }
        }
    }

    function mtpClicked(dev) {
        if (app.pickerMode) return;
        app.mtpDevice = dev.id;
        app.mtpDeviceVid = dev.vendor_id || "";
        app.mtpDevicePid = dev.product_id || "";
        app.mtpDeviceName = dev.name || dev.model || dev.manufacturer || "MTP";
        app.mtpStack = [];
        app.viewMode = "mtp";
        app.loadMtpLevel();
    }
    function mtpCrumbs() {
        var names = [];
        for (var i = 0; i < app.mtpStack.length; i++) names.push(app.mtpStack[i].name);
        return names;
    }
    function mtpErrorText(kind) {
        if (kind === "device_not_found") return app.isPt ? "Celular não encontrado. Desbloqueie e escolha Transferência de arquivos (MTP) na notificação USB." : "Phone not found. Unlock it and pick File transfer (MTP) in the USB notification.";
        if (kind === "busy") return app.isPt ? "O aparelho está ocupado em outra operação." : "The device is busy with another operation.";
        if (kind === "device_busy") return app.isPt ? "Aparelho ocupado ou sem permissão de acesso USB." : "Device busy or USB access denied.";
        if (kind === "list_failed") return app.isPt ? "O aparelho recusou listar esta pasta. Tente de novo." : "The device refused to list this folder. Try again.";
        if (kind === "path_not_found") return app.isPt ? "Pasta não encontrada no aparelho." : "Folder not found on the device.";
        if (kind === "storage_unavailable") return app.isPt ? "Nenhum armazenamento disponível. Desbloqueie o celular e escolha Transferência de arquivos (MTP) na notificação USB." : "No storage available. Unlock the phone and pick File transfer (MTP) in the USB notification.";
        return app.isPt ? "Erro ao ler o aparelho (" + kind + ")." : "Error reading the device (" + kind + ").";
    }
    function loadMtpLevel(keep) {
        var cmd = [app.backendBin, "--mtp-browse", app.mtpDevice];
        if (app.mtpStack.length > 0) {
            // Ids de objeto do Android só valem numa sessão MTP: a descida vai por NOME, da raiz do storage até a pasta
            cmd.push(String(app.mtpStack[0].storage_id));
            for (var i = 1; i < app.mtpStack.length; i++) cmd.push(app.mtpStack[i].name);
        }
        // keep = recarga silenciosa (depois de copiar/mover): mantém busca, lista e seleção até a resposta chegar
        if (keep !== true) {
            app.resetSearch("left");
            app.mtpBrowseItems = [];
            app.mtpSelected = [];
            app.mtpRetries = 0;
            app.mtpStatus = app.isPt ? "Carregando…" : "Loading…";
        }
        mtpRetryTimer.stop();
        if (mtpBrowseProc.running) mtpBrowseProc.running = false;
        mtpBrowseProc.command = cmd;
        mtpBrowseProc.running = true;
    }
    function mtpEnter(item) {
        if (app.mtpStack.length === 0) {
            app.mtpStack = [{ storage_id: item.id, folder_id: null, name: item.name }];
        } else {
            var top = app.mtpStack[app.mtpStack.length - 1];
            app.mtpStack = app.mtpStack.concat([{ storage_id: top.storage_id, folder_id: item.id, name: item.name }]);
        }
        app.loadMtpLevel();
    }
    // Categoria de um item do celular pela extensão (mesmas chips da busca local)
    function mtpCategory(item) {
        if (item.is_folder) return "folder";
        return KindTable.kindOf(item.name);
    }
    function mtpCounts() {
        var counts = { all: 0, audio: 0, image: 0, doc: 0, folder: 0, code: 0 };
        var match = app.makeNameMatcher(app.activeSearchQuery);
        for (var i = 0; i < app.mtpBrowseItems.length; i++) {
            var it = app.mtpBrowseItems[i];
            if (it.storage || !match(it.name)) continue;
            counts.all++;
            var c = app.mtpCategory(it);
            if (counts[c] !== undefined) counts[c]++;
        }
        return counts;
    }

    // Níveis da Toolbar: celular, depois cada storage/pasta. "mtp:N" = voltar mantendo N níveis da pilha.
    function mtpToolbarCrumbs() {
        var out = [{ label: app.mtpDeviceName, path: "mtp:0" }];
        for (var i = 0; i < app.mtpStack.length; i++) out.push({ label: app.mtpStack[i].name, path: "mtp:" + (i + 1) });
        return out;
    }
    // Atalho da primeira tela: entra no armazenamento já dentro de uma pasta (por nome)
    function mtpQuickOpen(storage, names) {
        var stack = [{ storage_id: storage.id, folder_id: null, name: storage.name }];
        for (var i = 0; i < names.length; i++) stack.push({ storage_id: storage.id, folder_id: null, name: names[i] });
        app.mtpStack = stack;
        app.loadMtpLevel();
    }
    function mtpMetaText() {
        var parts = [];
        for (var i = 0; i < app.mtpList.length; i++) {
            var d = app.mtpList[i];
            if (d.id !== app.mtpDevice) continue;
            if (d.manufacturer) parts.push(d.manufacturer);
            if (d.model) parts.push(d.model);
            parts.push("USB " + d.vendor_id + ":" + d.product_id);
        }
        return parts.join("  ·  ");
    }
    readonly property bool mtpConnected: {
        for (var i = 0; i < app.mtpList.length; i++) if (app.mtpList[i].id === app.mtpDevice) return true;
        return false;
    }
    function mtpTo(depth) {
        if (isNaN(depth) || depth < 0 || depth > app.mtpStack.length) return;
        app.mtpStack = app.mtpStack.slice(0, depth);
        app.loadMtpLevel();
    }
    function mtpUp() {
        if (app.mtpStack.length === 0) return;
        app.mtpStack = app.mtpStack.slice(0, -1);
        app.loadMtpLevel();
    }
    // ── Copiar, mover e colar com o celular ─────────────────────────────
    function mtpStorageId() { return app.mtpStack.length > 0 ? String(app.mtpStack[0].storage_id) : ""; }
    function mtpFolderRel() {
        var names = [];
        for (var i = 1; i < app.mtpStack.length; i++) names.push(app.mtpStack[i].name);
        return names.join("/");
    }
    function mtpRelOf(name) {
        var base = app.mtpFolderRel();
        return base === "" ? name : base + "/" + name;
    }
    function mtpSelectedItems() {
        var set = {};
        for (var i = 0; i < app.mtpSelected.length; i++) set[app.mtpSelected[i]] = true;
        var out = [];
        for (var j = 0; j < app.mtpBrowseItems.length; j++) {
            var it = app.mtpBrowseItems[j];
            if (!it.storage && set[it.name] === true) out.push(it);
        }
        return out;
    }
    function mtpSelectAll() {
        var match = app.makeNameMatcher(app.activeSearchQuery);
        var cat = app.activeCategoryFilter;
        var names = [];
        for (var i = 0; i < app.mtpBrowseItems.length; i++) {
            var it = app.mtpBrowseItems[i];
            if (it.storage || !match(it.name)) continue;
            if (cat !== "all" && app.mtpCategory(it) !== cat) continue;
            names.push(it.name);
        }
        app.mtpSelected = names;
    }
    function mtpCopy(cut) {
        if (app.mtpStack.length === 0) return;
        var items = app.mtpSelectedItems();
        if (items.length === 0) return;
        app.mtpClip = {
            device: app.mtpDevice,
            storage: app.mtpStorageId(),
            paths: items.map(function(it) { return app.mtpRelOf(it.name); }),
            action: cut ? "cut" : "copy"
        };
        // Zera a área local: só uma origem vale por vez
        app.clipboardPaths = [];
        app.clipboardAction = "";
        Quickshell.clipboardText = "";
        app.notify((cut ? (app.isPt ? "Recortado: " : "Cut: ") : (app.isPt ? "Copiado: " : "Copied: ")) + items.length + (app.isPt ? " item(ns) do celular" : " item(s) from the phone"));
    }
    function mtpBusy() { return app.transferState === "running" || app.transferState === "paused"; }
    // Cola dentro da pasta aberta do celular: do computador (envia) ou do próprio celular (copia/move lá dentro)
    function mtpPaste() {
        if (app.mtpBusy()) return;
        if (app.mtpStack.length === 0) {
            app.notify(app.isPt ? "Abra uma pasta do celular para colar." : "Open a phone folder to paste.");
            return;
        }
        var dest = app.mtpFolderRel() === "" ? "/" : app.mtpFolderRel();
        if (app.mtpClip) {
            var c = app.mtpClip;
            if (c.device !== app.mtpDevice || c.storage !== app.mtpStorageId()) {
                app.notify(app.isPt ? "Copiar entre armazenamentos do celular: copie para o computador e envie de volta." : "Between phone storages: copy to the computer first, then send back.");
                return;
            }
            var mode = c.action === "cut" ? "move" : "copy";
            app.startArchiveOp(mode, ["--mtp-relocate", app.mtpDevice, c.storage, dest, mode].concat(c.paths), c.paths[0].split("/").pop(), c.paths.length, dest);
            return;
        }
        var sources = app.clipboardSources();
        if (sources.length === 0) return;
        var m = app.clipboardAction === "cut" ? "move" : "copy";
        app.startArchiveOp(m, ["--mtp-push", app.mtpDevice, app.mtpStorageId(), dest, m].concat(sources), sources[0].split("/").pop(), sources.length, dest);
    }
    // Do celular para uma pasta local (colar no painel local ou "para o outro painel")
    function mtpPullTo(targetDir, mode, paths) {
        if (app.mtpBusy() || !targetDir) return;
        app.startArchiveOp(mode, ["--mtp-pull", app.mtpDevice, app.mtpStorageId(), targetDir, mode].concat(paths), paths[0].split("/").pop(), paths.length, targetDir);
    }
    function mtpPasteToLocal(targetDir) {
        var c = app.mtpClip;
        if (!c) return false;
        if (c.device !== app.mtpDevice) {
            app.notify(app.isPt ? "Esse item é de outro celular." : "That item belongs to another phone.");
            return true;
        }
        var mode = c.action === "cut" ? "move" : "copy";
        app.startArchiveOp(mode, ["--mtp-pull", c.device, c.storage, targetDir, mode].concat(c.paths), c.paths[0].split("/").pop(), c.paths.length, targetDir);
        return true;
    }
    function mtpToOtherPane(mode) {
        if (!app.isSplit) return;
        var items = app.mtpSelectedItems();
        if (items.length === 0) return;
        app.mtpPullTo(app.rightPath, mode, items.map(function(it) { return app.mtpRelOf(it.name); }));
    }
    // ── Abrir, renomear, nova pasta e teclado no celular ────────────────
    property var mtpRowNames: []
    property bool mtpOpenPending: false
    property bool renameIsMtp: false
    property string mtpPendingRename: ""

    // Pasta: entra. Arquivo: baixa para o cache temporário (com o cartão de progresso) e abre com o app padrão.
    function mtpOpenItem(item) {
        if (app.pickerMode) return;
        if (item.storage || item.is_folder) { app.mtpEnter(item); return; }
        if (app.mtpBusy() || app.mtpStack.length === 0) return;
        var cache = Quickshell.env("XDG_RUNTIME_DIR");
        if (!cache) { app.notify(app.isPt ? "Sem pasta temporária para abrir o arquivo." : "No temporary folder to open the file."); return; }
        cache = cache + "/kappa/mtp-open";
        app.mtpOpenPending = true;
        app.startArchiveOp("copy", ["--mtp-pull", app.mtpDevice, app.mtpStorageId(), cache, "copy", app.mtpRelOf(item.name)], item.name, 1, cache);
    }
    function mtpOpenSelected() {
        var items = app.mtpSelectedItems();
        if (items.length === 1) app.mtpOpenItem(items[0]);
    }
    function mtpMove(delta, extend) {
        var names = app.mtpRowNames;
        if (!names || names.length === 0) return;
        var cur = -1;
        var last = app.mtpSelected.length > 0 ? app.mtpSelected[app.mtpSelected.length - 1] : "";
        if (app.mtpAnchor !== "" && app.mtpSelected.indexOf(app.mtpAnchor) >= 0 && !extend) last = app.mtpAnchor;
        cur = names.indexOf(last);
        var next = cur < 0 ? (delta > 0 ? 0 : names.length - 1) : Math.max(0, Math.min(names.length - 1, cur + delta));
        if (extend && app.mtpAnchor !== "" && names.indexOf(app.mtpAnchor) >= 0) {
            var a = names.indexOf(app.mtpAnchor);
            app.mtpSelected = names.slice(Math.min(a, next), Math.max(a, next) + 1);
        } else {
            app.mtpAnchor = names[next];
            app.mtpSelected = [names[next]];
        }
    }
    property string mtpAnchor: ""

    function startMtpRename() {
        var items = app.mtpSelectedItems();
        if (items.length !== 1) return;
        app.renameIsMtp = true;
        app.renameTargetItem = { name: items[0].name, path: app.mtpRelOf(items[0].name), is_dir: items[0].is_folder };
        app.showRenameModal = true;
        renameModal.open({ name: items[0].name, is_dir: items[0].is_folder });
    }
    function mtpNewFolder() {
        if (app.mtpBusy()) return;
        if (app.mtpStack.length === 0) {
            app.notify(app.isPt ? "Abra uma pasta do celular para criar a nova pasta." : "Open a phone folder to create the new folder.");
            return;
        }
        var parent = app.mtpFolderRel() === "" ? "/" : app.mtpFolderRel();
        mtpMkdirProc.command = [app.backendBin, "--mtp-mkdir", app.mtpDevice, app.mtpStorageId(), parent, app.isPt ? "Nova pasta" : "New Folder"];
        mtpMkdirProc.running = true;
    }
    Process {
        id: mtpMkdirProc
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    var data = JSON.parse(this.text);
                    if (!data.ok) { app.errorMessage = data.error || ""; return; }
                    // Depois de recarregar a pasta, seleciona a nova e já abre o renomear (como no local)
                    app.mtpPendingRename = data.name;
                    app.loadMtpLevel(true);
                } catch (e) {
                    app.errorMessage = app.isPt ? "Resposta inválida do aparelho." : "Invalid response from the device.";
                }
            }
        }
    }
    Process {
        id: mtpRenameProc
        property string newName: ""
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    var data = JSON.parse(this.text);
                    if (!data.ok) { app.errorMessage = data.error || ""; return; }
                    app.mtpSelected = [data.name];
                    app.loadMtpLevel(true);
                } catch (e) {
                    app.errorMessage = app.isPt ? "Resposta inválida do aparelho." : "Invalid response from the device.";
                }
            }
        }
    }
    // Painel inicial (viewMode "dash"): clique na marca da Titlebar ou Ctrl+Home.
    // Abrir pasta a partir dele volta ao modo lista normal (loadFolder já faz isso).
    function openDashboard() {
        if (app.pickerMode) return;
        if (app.isSplit) app.toggleSplit();
        app.viewMode = "dash";
        app.forceActiveFocus();
    }

    function closeMtp() {
        if (mtpBrowseProc.running) mtpBrowseProc.running = false;
        app.mtpStack = [];
        app.viewMode = "list";
    }
    property string cloudBusy: ""
    property string cloudUnmounting: ""
    function refreshCloud() { cloudProc.running = true; }
    function cloudClicked(remote) {
        if (app.cloudBusy !== "") return;
        if (remote.mounted && remote.path) { app.navigateAnyPane(remote.path); return; }
        app.cloudBusy = remote.name;
        app.notify(app.isPt ? "Montando " + remote.name + "…" : "Mounting " + remote.name + "…");
        cloudMountProc.command = [app.backendBin, "--cloud-mount", remote.name];
        cloudMountProc.running = true;
    }
    function cloudUnmount(name) {
        if (app.cloudUnmounting !== "") return;
        app.cloudUnmounting = name;
        cloudUnmountProc.command = [app.backendBin, "--cloud-unmount", name];
        cloudUnmountProc.running = true;
    }
    function navigateAnyPane(path) {
        if (app.isSplit && app.activePane === "right") app.loadRightFolder(path); else app.loadFolder(path);
    }
    function notify(message) {
        app.statusNotice = message;
        noticeTimer.restart();
    }

    // ── Lixeira navegável (viewMode "trash") ─────────────────────────────
    function openTrash() {
        if (app.pickerMode) return;
        app.viewMode = "trash";
        app.clearSelection("left");
        app.clearSelection("right");
        app.selectedItem = null;
        app.rightSelectedItem = null;
        trashView.refreshTrash();
        trashView.forceActiveFocus();
    }
    property string trashActKind: ""
    Process {
        id: trashActProc
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    var parsed = JSON.parse(this.text);
                    if (parsed.conflicts && parsed.conflicts.length > 0) {
                        app.errorMessage = app.isPt
                            ? "Já há um item no caminho original de " + parsed.conflicts.length + " item(ns): nada foi sobrescrito."
                            : "An item already exists at the original path of " + parsed.conflicts.length + " item(s): nothing was overwritten.";
                    } else if (!parsed.ok && parsed.error) {
                        app.errorMessage = parsed.error;
                    }
                } catch (e) {}
                app.trashActKind = "";
                trashView.refreshTrash();
            }
        }
    }
    function trashRestore(ids) {
        if (!ids || ids.length === 0 || trashActProc.running) return;
        app.trashActKind = "restore";
        trashActProc.command = [app.backendBin, "--trash-restore"].concat(ids);
        trashActProc.running = true;
    }
    function trashPurge(ids) {
        if (!ids || ids.length === 0 || trashActProc.running) return;
        app.trashActKind = "purge";
        trashActProc.command = [app.backendBin, "--trash-purge"].concat(ids);
        trashActProc.running = true;
    }
    function trashEmpty() {
        if (trashActProc.running) return;
        app.trashActKind = "empty";
        trashActProc.command = [app.backendBin, "--trash-empty"];
        trashActProc.running = true;
    }

    // ── Desfazer (Ctrl+Z): pilha só em memória, nunca gravada em disco ────
    // Entradas: {kind:"rename", oldPath, newPath, labelPt, labelEn}
    //           {kind:"moveBack", pairs:[[origem, destinoFinal],...], ...}
    //           {kind:"trashPaths", paths:[...], ...}        (desfaz cópia/pasta nova -> lixeira)
    //           {kind:"restoreLatest", items:[{path,since}], ...} (desfaz mandar para a lixeira)
    property var undoStack: []
    property var undoSteps: []
    property var undoCurrent: null
    readonly property var undoTop: app.undoStack.length > 0 ? app.undoStack[app.undoStack.length - 1] : null

    function pushUndo(entry) {
        var stack = app.undoStack.slice();
        stack.push(entry);
        if (stack.length > 50) stack.shift();
        app.undoStack = stack;
    }
    function undoText(entry) {
        return app.isPt ? entry.labelPt : entry.labelEn;
    }
    function anyCloud(paths) {
        for (var i = 0; i < paths.length; i++) if (app.isCloudPath(paths[i])) return true;
        return false;
    }
    function refreshAfterUndo() {
        if (app.viewMode === "trash") trashView.refreshTrash();
        else app.refreshPanes();
    }
    function finishUndo(ok, message) {
        var entry = app.undoCurrent;
        app.undoCurrent = null;
        app.undoSteps = [];
        if (ok && entry) {
            app.notify(app.isPt ? "Desfeito: " + entry.labelPt : "Undone: " + entry.labelEn);
        } else if (message) {
            app.errorMessage = message;
            app.notify(message);
        }
        app.refreshAfterUndo();
    }

    Process {
        id: undoProc
        stdout: StdioCollector {
            onStreamFinished: {
                var text = (this.text || "").trim();
                var ok = false, err = "";
                var lines = text.split("\n");
                for (var i = 0; i < lines.length; i++) {
                    if (!lines[i]) continue;
                    try {
                        var ev = JSON.parse(lines[i]);
                        if (ev.event === "done" || ev.ok === true) ok = true;
                        else if (ev.event === "error") err = ev.error || "";
                        else if (ev.ok === false) err = ev.error || (app.isPt ? "A operação falhou." : "The operation failed.");
                    } catch (e) {}
                }
                if (ok) app.runNextUndoStep();
                else app.finishUndo(false, err || (app.isPt ? "Não deu para desfazer." : "Could not undo."));
            }
        }
    }
    function runNextUndoStep() {
        if (app.undoSteps.length === 0) { app.finishUndo(true, ""); return; }
        var step = app.undoSteps[0];
        app.undoSteps = app.undoSteps.slice(1);
        undoProc.command = [app.backendBin].concat(step);
        undoProc.running = true;
    }

    Process {
        id: undoExistsProc
        stdout: StdioCollector {
            onStreamFinished: {
                var occupied = [];
                try {
                    var parsed = JSON.parse(this.text);
                    occupied = parsed.existing || [];
                } catch (e) {}
                if (occupied.length > 0 || !app.undoCurrent) {
                    app.finishUndo(false, occupied.length > 0
                        ? (app.isPt ? "Nome original ocupado: " + occupied[0] : "Original name is taken: " + occupied[0])
                        : (app.isPt ? "Não deu para desfazer." : "Could not undo."));
                    return;
                }
                // Ocupação conferida: devolve cada item para a pasta original dele
                var steps = [];
                var pairs = app.undoCurrent.pairs;
                for (var i = 0; i < pairs.length; i++)
                    steps.push(["--transfer", "move", app.parentOf(pairs[i][0]), pairs[i][1]]);
                app.undoSteps = steps;
                app.pendingSelectPaths = pairs.map(function(p) { return p[0]; });
                app.runNextUndoStep();
            }
        }
    }

    function undoLast() {
        if (app.undoCurrent || undoProc.running || undoExistsProc.running) return;
        if (app.undoStack.length === 0) return;
        var stack = app.undoStack.slice();
        var entry = stack.pop();
        app.undoStack = stack;
        app.undoCurrent = entry;
        if (entry.kind === "rename") {
            var oldName = entry.oldPath.substring(entry.oldPath.lastIndexOf("/") + 1);
            app.undoSteps = [["--rename", entry.newPath, oldName]];
            app.pendingSelectPaths = [entry.oldPath];
            app.runNextUndoStep();
        } else if (entry.kind === "trashPaths") {
            app.undoSteps = entry.paths.filter(function(p) { return !app.isCloudPath(p); })
                                       .map(function(p) { return ["--trash", p]; });
            if (app.undoSteps.length === 0) app.finishUndo(false, app.isPt ? "Não deu para desfazer." : "Could not undo.");
            else app.runNextUndoStep();
        } else if (entry.kind === "restoreLatest") {
            app.undoSteps = entry.items.map(function(it) { return ["--trash-restore-latest", it.path, String(it.since)]; });
            app.pendingSelectPaths = entry.items.map(function(it) { return it.path; });
            app.runNextUndoStep();
        } else if (entry.kind === "batch") {
            var inverted = entry.pairs.map(function(p) {
                return { from: p[1], to_name: p[0].substring(p[0].lastIndexOf("/") + 1) };
            });
            app.undoSteps = [["--batch-rename-apply", JSON.stringify(inverted)]];
            app.pendingSelectPaths = entry.pairs.map(function(p) { return p[0]; });
            app.runNextUndoStep();
        } else if (entry.kind === "moveBack") {
            var originals = entry.pairs.map(function(p) { return p[0]; });
            undoExistsProc.command = [app.backendBin, "--exists-json"].concat(originals);
            undoExistsProc.running = true;
        } else {
            app.finishUndo(false, app.isPt ? "Não deu para desfazer." : "Could not undo.");
        }
    }
    Process {
        id: cloudProc
        command: [app.backendBin, "--cloud-json"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    var data = JSON.parse(this.text);
                    app.cloudList = data.ok ? (data.remotes || []) : [];
                } catch (e) { app.cloudList = []; }
            }
        }
    }
    Process {
        id: cloudMountProc
        stdout: StdioCollector {
            onStreamFinished: {
                var name = app.cloudBusy;
                app.cloudBusy = "";
                try {
                    var data = JSON.parse(this.text);
                    app.refreshCloud();
                    if (data.ok && data.path) {
                        app.navigateAnyPane(data.path);
                    } else {
                        app.errorMessage = app.isPt
                            ? "Não foi possível montar \"" + name + "\". Se o login expirou, rode no terminal: rclone config reconnect " + name + ":"
                            : "Could not mount \"" + name + "\". If the login expired, run in a terminal: rclone config reconnect " + name + ":";
                    }
                } catch (e) {
                    app.errorMessage = app.isPt ? "Falha ao montar a nuvem" : "Failed to mount the cloud";
                }
            }
        }
    }
    Process {
        id: cloudUnmountProc
        stdout: StdioCollector {
            onStreamFinished: {
                var name = app.cloudUnmounting;
                app.cloudUnmounting = "";
                try {
                    var data = JSON.parse(this.text);
                    if (data.ok) {
                        // Se estava dentro da nuvem, volta para a home antes que o caminho suma
                        for (var i = 0; i < app.cloudList.length; i++) {
                            var r = app.cloudList[i];
                            if (r.name === name && r.path && app.currentPath.indexOf(r.path) === 0) app.loadFolder(app.homeDir);
                        }
                    } else {
                        app.errorMessage = app.isPt ? "Não foi possível desmontar \"" + name + "\" (há arquivos em uso?)" : "Could not unmount \"" + name + "\" (files in use?)";
                    }
                } catch (e) {}
                app.refreshCloud();
            }
        }
    }

    // Servidores SSH (SFTP) via sshfs: o Kappa só lista alvos usuario@host[:porta] (sem senha) e monta/desmonta.
    // Chaves, agent e known_hosts ficam com o OpenSSH; a senha opcional vai pelo stdin, nunca por argumento.
    property var sshList: []
    property bool sshAvailable: false
    property string sshBusy: ""
    property string sshUnmounting: ""
    property string sshPendingPassword: ""
    function refreshSsh() { sshProc.running = true; }
    function openConnect(target, hint) {
        app.showConnectModal = true;
        connectModal.open(target || "", hint || "");
    }
    function sshClicked(server) {
        if (app.sshBusy !== "") return;
        if (server.mounted && server.path) { app.navigateAnyPane(server.path); return; }
        app.sshConnect(server.name, "");
    }
    function sshConnect(target, password) {
        if (app.sshBusy !== "") return;
        app.sshBusy = target;
        app.sshPendingPassword = password;
        app.notify(app.isPt ? "Conectando a " + target + "…" : "Connecting to " + target + "…");
        sshMountProc.command = password !== "" ? [app.backendBin, "--ssh-mount", target, "--password-stdin"] : [app.backendBin, "--ssh-mount", target];
        sshMountProc.running = true;
    }
    function sshUnmount(name) {
        if (app.sshUnmounting !== "") return;
        app.sshUnmounting = name;
        sshUnmountProc.command = [app.backendBin, "--ssh-unmount", name];
        sshUnmountProc.running = true;
    }
    function sshForget(name) {
        sshForgetProc.command = [app.backendBin, "--ssh-forget", name];
        sshForgetProc.running = true;
    }
    Process {
        id: sshProc
        command: [app.backendBin, "--ssh-json"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    var data = JSON.parse(this.text);
                    app.sshAvailable = data.ok && data.available === true;
                    app.sshList = data.ok ? (data.servers || []) : [];
                } catch (e) { app.sshList = []; app.sshAvailable = false; }
            }
        }
    }
    Process {
        id: sshMountProc
        stdinEnabled: true
        onStarted: {
            if (app.sshPendingPassword !== "") {
                sshMountProc.write(app.sshPendingPassword + "\n");
                app.sshPendingPassword = "";
            }
        }
        stdout: StdioCollector {
            onStreamFinished: {
                var target = app.sshBusy;
                var usedPassword = sshMountProc.command.indexOf("--password-stdin") >= 0;
                app.sshBusy = "";
                app.sshPendingPassword = "";
                try {
                    var data = JSON.parse(this.text);
                    app.refreshSsh();
                    if (data.ok && data.path) {
                        app.navigateAnyPane(data.path);
                    } else if (data.kind === "Auth") {
                        app.openConnect(target, usedPassword
                            ? (app.isPt ? "Login recusado: confira usuário e senha." : "Login refused: check the user and password.")
                            : (app.isPt ? "Sem chave SSH válida para este servidor: digite a senha." : "No valid SSH key for this server: enter the password."));
                    } else if (data.kind === "HostKey") {
                        app.errorMessage = app.isPt
                            ? "Host \"" + target + "\" desconhecido ou com chave alterada. Confirme no terminal: ssh " + target
                            : "Host \"" + target + "\" is unknown or its key changed. Confirm in a terminal: ssh " + target;
                    } else if (data.kind === "Network") {
                        app.errorMessage = app.isPt ? "Não foi possível alcançar \"" + target + "\" (rede, porta ou servidor desligado)" : "Could not reach \"" + target + "\" (network, port or server down)";
                    } else if (data.kind === "Missing") {
                        app.errorMessage = app.isPt ? "Instale o sshfs para conectar a servidores SSH" : "Install sshfs to connect to SSH servers";
                    } else {
                        app.errorMessage = (app.isPt ? "Não foi possível conectar: " : "Could not connect: ") + (data.error || target);
                    }
                } catch (e) {
                    app.errorMessage = app.isPt ? "Falha ao conectar ao servidor" : "Failed to connect to the server";
                }
            }
        }
    }
    Process {
        id: sshUnmountProc
        stdout: StdioCollector {
            onStreamFinished: {
                var name = app.sshUnmounting;
                app.sshUnmounting = "";
                try {
                    var data = JSON.parse(this.text);
                    if (data.ok) {
                        for (var i = 0; i < app.sshList.length; i++) {
                            var r = app.sshList[i];
                            if (r.name === name && r.path && app.currentPath.indexOf(r.path) === 0) app.loadFolder(app.homeDir);
                        }
                    } else {
                        app.errorMessage = app.isPt ? "Não foi possível desmontar \"" + name + "\" (há arquivos em uso?)" : "Could not unmount \"" + name + "\" (files in use?)";
                    }
                } catch (e) {}
                app.refreshSsh();
            }
        }
    }
    Process {
        id: sshForgetProc
        stdout: StdioCollector { onStreamFinished: app.refreshSsh() }
    }

    function mountAndOpenDevice(device) {
        if (device.device_block) {
            mountProc.command = [app.backendBin, "--mount-device", device.device_block];
            mountProc.running = true;
        } else if (device.path) {
            if (app.isSplit && app.activePane === "right") {
                loadRightFolder(device.path);
            } else {
                loadFolder(device.path);
            }
        }
    }

    function ejectDevice(blockOrPath) {
        ejectProc.command = [app.backendBin, "--eject-device", blockOrPath];
        ejectProc.running = true;
    }

    // Processo de renomear (o próprio): sucesso confirmado aqui alimenta a pilha de desfazer
    property var renameUndoPending: null
    Process {
        id: renameProc
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    var data = JSON.parse(this.text);
                    if (data.ok) {
                        if (app.renameUndoPending) app.pushUndo(app.renameUndoPending);
                    } else if (data.error) {
                        app.errorMessage = data.error;
                    }
                } catch (e) {}
                app.renameUndoPending = null;
            }
        }
        onExited: {
            if (app.isSplit && app.activePane === "right") {
                app.loadRightFolder(app.rightPath);
            } else {
                app.loadFolder(app.currentPath);
            }
        }
    }

    // Processo de criação de pasta: ao terminar, a nova pasta já abre para renomear
    Process {
        id: newFolderProc
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    var data = JSON.parse(this.text);
                    if (data.ok && data.path) {
                        if (!app.isCloudPath(data.path)) {
                            var folderLabel = data.path.substring(data.path.lastIndexOf("/") + 1);
                            app.pushUndo({ kind: "trashPaths", paths: [data.path],
                                labelPt: "criar pasta \"" + folderLabel + "\"",
                                labelEn: "create folder \"" + folderLabel + "\"" });
                        }
                        app.pendingRenamePath = data.path;
                        if (app.isSplit && app.activePane === "right") {
                            app.loadRightFolder(app.rightPath);
                        } else {
                            app.loadFolder(app.currentPath);
                        }
                    } else if (data.error) {
                        app.errorMessage = data.error;
                    }
                } catch (e) {}
            }
        }
    }

    function createNewFolder() {
        if (app.mtpActive) { app.mtpNewFolder(); return; }
        var targetDir = (app.isSplit && app.activePane === "right") ? app.rightPath : app.currentPath;
        var folderName = app.isPt ? "Nova pasta" : "New Folder";
        newFolderProc.command = [app.backendBin, "--new-folder", targetDir, folderName];
        newFolderProc.running = true;
    }

    // Seleciona (e/ou abre renomear) itens recém-criados depois que a listagem carrega
    function applyPendingSelection(pane) {
        var list = pane === "right" ? app.rightEntries : app.currentEntries;
        var ownsPending = function(path) {
            var dir = path.substring(0, path.lastIndexOf("/")) || "/";
            return dir === (pane === "right" ? app.rightPath : app.currentPath);
        };

        if (app.pendingRenamePath !== "" && ownsPending(app.pendingRenamePath)) {
            for (var i = 0; i < list.length; i++) {
                if (list[i].path === app.pendingRenamePath) {
                    app.setSelection(pane, [list[i].path], list[i]);
                    app.selectionAnchor = list[i].path;
                    app.pendingRenamePath = "";
                    app.startRename(list[i]);
                    return;
                }
            }
        }

        if (app.pendingSelectPaths.length > 0) {
            var wanted = {};
            var mine = [];
            for (var k = 0; k < app.pendingSelectPaths.length; k++) {
                if (ownsPending(app.pendingSelectPaths[k])) mine.push(app.pendingSelectPaths[k]);
            }
            for (var m = 0; m < mine.length; m++) wanted[mine[m]] = true;
            var found = [];
            var first = null;
            for (var j = 0; j < list.length; j++) {
                if (wanted[list[j].path]) {
                    found.push(list[j].path);
                    if (!first) first = list[j];
                }
            }
            if (found.length > 0) {
                app.setSelection(pane, found, first);
                app.selectionAnchor = first.path;
                app.pendingSelectPaths = app.pendingSelectPaths.filter(function(p) { return !wanted[p]; });
            }
        }
    }

    // ── Seleção ──────────────────────────────────────────────────────────
    function activeEntries() {
        return (app.isSplit && app.activePane === "right") ? app.rightEntries : app.currentEntries;
    }

    function activePaths() {
        return (app.isSplit && app.activePane === "right") ? app.rightSelectedPaths : app.selectedPaths;
    }

    function setSelection(pane, paths, primary) {
        if (pane === "right") {
            app.rightSelectedPaths = paths;
            app.rightSelectedItem = primary;
        } else {
            app.selectedPaths = paths;
            app.selectedItem = primary;
        }
    }

    function clearSelection(pane) {
        app.setSelection(pane, [], null);
        app.selectionAnchor = "";
    }

    function selectedItems() {
        var set = {};
        var paths = app.activePaths();
        for (var i = 0; i < paths.length; i++) set[paths[i]] = true;
        var list = app.activeEntries();
        var out = [];
        for (var j = 0; j < list.length; j++) {
            if (set[list[j].path]) out.push(list[j]);
        }
        return out;
    }

    // Itens-alvo de uma ação: a seleção inteira se o item clicado faz parte dela, senão só o item
    function targetsFor(item) {
        var sel = app.selectedItems();
        if (item && item.path) {
            for (var i = 0; i < sel.length; i++) {
                if (sel[i].path === item.path) return sel;
            }
            return [item];
        }
        return sel;
    }

    function indexOfPath(list, path) {
        for (var i = 0; i < list.length; i++) {
            if (list[i].path === path) return i;
        }
        return -1;
    }

    function rangePaths(list, fromPath, toPath) {
        var a = app.indexOfPath(list, fromPath);
        var b = app.indexOfPath(list, toPath);
        if (a < 0 || b < 0) return [toPath];
        var lo = Math.min(a, b);
        var hi = Math.max(a, b);
        var out = [];
        for (var i = lo; i <= hi; i++) out.push(list[i].path);
        return out;
    }

    function clickItem(pane, item, modifiers) {
        var right = pane === "right";
        if (app.isSplit) app.activePane = right ? "right" : "left";
        var list = right ? app.rightEntries : app.currentEntries;
        var paths = (right ? app.rightSelectedPaths : app.selectedPaths).slice();
        var ctrl = (modifiers & Qt.ControlModifier) !== 0;
        var shift = (modifiers & Qt.ShiftModifier) !== 0;

        if (shift && app.selectionAnchor !== "" && app.indexOfPath(list, app.selectionAnchor) >= 0) {
            app.setSelection(pane, app.rangePaths(list, app.selectionAnchor, item.path), item);
        } else if (ctrl) {
            var at = paths.indexOf(item.path);
            if (at >= 0) {
                paths.splice(at, 1);
                var keep = paths.length > 0 ? list[app.indexOfPath(list, paths[paths.length - 1])] : null;
                app.setSelection(pane, paths, keep || null);
            } else {
                paths.push(item.path);
                app.setSelection(pane, paths, item);
            }
            app.selectionAnchor = item.path;
        } else {
            app.setSelection(pane, [item.path], item);
            app.selectionAnchor = item.path;
        }
    }

    function selectAll() {
        if (app.mtpActive) { app.mtpSelectAll(); return; }
        var pane = (app.isSplit && app.activePane === "right") ? "right" : "left";
        var list = app.activeEntries();
        if (!list || list.length === 0) return;
        var all = [];
        for (var i = 0; i < list.length; i++) all.push(list[i].path);
        var cur = pane === "right" ? app.rightSelectedItem : app.selectedItem;
        app.setSelection(pane, all, cur || list[0]);
        if (app.selectionAnchor === "") app.selectionAnchor = list[0].path;
    }

    // ── Área de transferência ────────────────────────────────────────────
    function copyItem(item) {
        if (item === null && app.mtpActive) { app.mtpCopy(false); return; }
        var targets = app.targetsFor(item);
        if (targets.length === 0) return;
        app.mtpClip = null;
        app.clipboardPaths = targets.map(function(t) { return t.path; });
        app.clipboardAction = "copy";
        Quickshell.clipboardText = app.clipboardPaths.map(function(p) { return KappaSafe.fileUrl(p); }).join("\n");
    }

    function cutItem(item) {
        if (app.pickerMode) return;
        if (item === null && app.mtpActive) { app.mtpCopy(true); return; }
        var targets = app.targetsFor(item);
        if (targets.length === 0) return;
        app.mtpClip = null;
        app.clipboardPaths = targets.map(function(t) { return t.path; });
        app.clipboardAction = "cut";
        Quickshell.clipboardText = app.clipboardPaths.map(function(p) { return KappaSafe.fileUrl(p); }).join("\n");
    }

    function clipboardSources() {
        if (app.clipboardPaths.length > 0) return app.clipboardPaths;
        // Texto vindo de fora só vale como arquivos se for uma lista de URIs file:// (não aceita "/etc/shadow" solto)
        return KappaSafe.pathsFromClipboard(Quickshell.clipboardText);
    }

    function pasteItem() {
        if (app.pickerMode) return;
        if (app.mtpActive) { app.mtpPaste(); return; }
        var targetDir = (app.isSplit && app.activePane === "right") ? app.rightPath : app.currentPath;
        if (app.mtpClip) {
            if (app.transferState === "running" || app.transferState === "paused") return;
            app.mtpPasteToLocal(targetDir);
            return;
        }
        var sources = app.clipboardSources();
        if (sources.length === 0) return;
        if (app.transferState === "running" || app.transferState === "paused") return;
        app.startTransfer(app.clipboardAction === "cut" ? "move" : "copy", sources, targetDir);
    }

    // ── Transferência com progresso ──────────────────────────────────────
    Process {
        id: transferProc
        stdout: SplitParser {
            onRead: function(line) { app.onTransferLine(line); }
        }
        onExited: function(code) {
            if (app.transferState === "running" || app.transferState === "paused") {
                if (app.transferCancelled) {
                    app.transferState = "idle";
                } else if (code !== 0) {
                    app.transferState = "error";
                }
            }
            app.refreshPanes();
        }
    }

    Process { id: cleanupProc }

    Timer {
        id: transferHideTimer
        interval: 3500
        onTriggered: if (app.transferState === "done") app.transferState = "idle"
    }

    function refreshPanes() {
        if (app.viewMode === "trash") { trashView.refreshTrash(); return; }
        // Com o celular aberto, loadFolder tiraria a tela do MTP: recarrega só o celular (e o painel local do split)
        if (app.viewMode === "mtp") {
            app.loadMtpLevel(true);
            if (app.isSplit) app.loadRightFolder(app.rightPath);
            return;
        }
        app.loadFolder(app.currentPath);
        if (app.isSplit) app.loadRightFolder(app.rightPath);
    }

    // Conflitos de nome: confere no backend antes de copiar/mover; o modal só abre se houver algum
    property var pendingTransfer: null
    property bool showConflictModal: false

    function startTransfer(mode, sources, destDir) {
        if (app.pickerMode) return;
        if (conflictsProc.running || app.showConflictModal) {
            app.notify(app.isPt ? "Espere a operação atual terminar." : "Wait for the current operation to finish.");
            return;
        }
        app.pendingTransfer = { mode: mode, sources: sources.slice(), destDir: destDir };
        conflictsProc.command = [app.backendBin, "--conflicts-json", destDir].concat(sources);
        conflictsProc.running = true;
    }

    Process {
        id: conflictsProc
        stdout: StdioCollector {
            onStreamFinished: {
                var pending = app.pendingTransfer;
                app.pendingTransfer = null;
                if (!pending) return;
                var conflicts = [];
                try {
                    var parsed = JSON.parse(this.text);
                    if (parsed.ok === true && Array.isArray(parsed.conflicts)) conflicts = parsed.conflicts;
                } catch (e) {}
                // Sem conflito (ou saída inválida): copia/move como antes
                if (conflicts.length === 0) {
                    app.runTransfer(pending.mode, pending.sources, pending.destDir, null);
                    return;
                }
                app.pendingTransfer = pending;
                app.showConflictModal = true;
                conflictModal.open(conflicts);
            }
        }
    }

    function runTransfer(mode, sources, destDir, policy) {
        transferHideTimer.stop();
        // Itens pulados não saem, então ficam fora do desfazer (alinha com "paths" do done)
        app.transferSources = policy
            ? sources.filter(function(s) { return policy[s.split("/").pop()] !== "skip"; })
            : sources.slice();
        app.transferIsLocalTransfer = true;
        app.transferMode = mode;
        app.transferDestDir = destDir;
        app.transferName = sources.length > 0 ? sources[0].split("/").pop() : "";
        app.transferIndex = 0;
        app.transferItems = sources.length;
        app.transferDone = 0;
        app.transferTotal = 0;
        app.transferSpeed = 0;
        app.transferDest = "";
        app.transferCancelled = false;
        app.transferState = "running";
        var args = [app.backendBin, "--transfer", mode, destDir];
        if (policy) args = args.concat(["--policy", JSON.stringify(policy)]);
        transferProc.command = args.concat(sources);
        transferProc.running = true;
    }

    // Compactar (zip/tar.gz) e extrair: mesmo cartão de progresso e mesmo cancelamento da cópia
    function startArchiveOp(mode, args, name, items, destDir) {
        if (app.transferState === "running" || app.transferState === "paused") return;
        transferHideTimer.stop();
        app.transferIsLocalTransfer = false;
        app.transferSources = [];
        app.transferMode = mode;
        app.transferDestDir = destDir;
        app.transferName = name;
        app.transferIndex = 0;
        app.transferItems = items;
        app.transferDone = 0;
        app.transferTotal = 0;
        app.transferSpeed = 0;
        app.transferSkipped = 0;
        app.transferDest = "";
        app.transferCancelled = false;
        app.transferState = "running";
        transferProc.command = [app.backendBin].concat(args);
        transferProc.running = true;
    }

    function compressItems(item, format) {
        if (app.pickerMode) return;
        var targets = app.targetsFor(item);
        if (targets.length === 0) return;
        var destDir = (app.isSplit && app.activePane === "right") ? app.rightPath : app.currentPath;
        var paths = targets.map(function(t) { return t.path; });
        var base = targets.length > 1 ? (app.isSplit && app.activePane === "right" ? app.rightFolderName : app.currentFolderName) : "-";
        app.startArchiveOp("compress", ["--compress", format, destDir, base].concat(paths), targets[0].name, targets.length, destDir);
    }

    function extractItem(item) {
        if (app.pickerMode) return;
        if (!item || !item.path) return;
        var destDir = (app.isSplit && app.activePane === "right") ? app.rightPath : app.currentPath;
        app.startArchiveOp("extract", ["--extract", item.path, destDir], item.name, 1, destDir);
    }

    function onTransferLine(line) {
        var ev;
        try { ev = JSON.parse(line); } catch (e) { return; }
        if (ev.event === "start") {
            app.transferTotal = ev.total || 0;
            app.transferItems = ev.items || app.transferItems;
        } else if (ev.event === "progress") {
            app.transferDone = ev.done || 0;
            app.transferTotal = ev.total || app.transferTotal;
            app.transferIndex = ev.index || 0;
            app.transferItems = ev.items || app.transferItems;
            app.transferName = ev.name || app.transferName;
            app.transferDest = ev.dest || "";
            app.transferSpeed = ev.speed || 0;
        } else if (ev.event === "done") {
            app.transferState = "done";
            app.transferDone = ev.bytes || app.transferDone;
            app.transferSeconds = ev.seconds || 0;
            app.transferDest = "";
            app.transferSkipped = ev.skipped || 0;
            if (app.transferSkipped > 0) {
                var skippedN = app.transferSkipped;
                app.notify(app.isPt
                    ? skippedN + (skippedN === 1 ? " item pulado" : " itens pulados")
                    : skippedN + (skippedN === 1 ? " item skipped" : " items skipped"));
            }
            app.pendingSelectPaths = ev.paths || [];
            if (app.mtpOpenPending) {
                app.mtpOpenPending = false;
                var opened = (ev.paths || [])[0];
                app.pendingSelectPaths = [];
                if (opened) {
                    app.pendingOpenPath = opened;
                    openProc.command = [app.backendBin, "--open", opened];
                    openProc.running = true;
                }
            }
            if (app.transferMode === "move") {
                app.clipboardPaths = [];
                app.clipboardAction = "";
                app.mtpClip = null;
            }
            // Desfazer: só transferência local concluída entra na pilha (nuvem/SSH/celular ficam fora)
            if (app.transferIsLocalTransfer && ev.paths && ev.paths.length > 0) {
                var created = ev.paths.slice();
                var n = created.length;
                if (app.transferMode === "copy" && !app.anyCloud(created)) {
                    app.pushUndo({ kind: "trashPaths", paths: created,
                        labelPt: "copiar " + n + (n === 1 ? " item" : " itens"),
                        labelEn: "copy " + n + (n === 1 ? " item" : " items") });
                } else if (app.transferMode === "move") {
                    var pairs = [];
                    var allPaths = [];
                    for (var pi = 0; pi < app.transferSources.length && pi < created.length; pi++) {
                        pairs.push([app.transferSources[pi], created[pi]]);
                        allPaths.push(app.transferSources[pi]);
                        allPaths.push(created[pi]);
                    }
                    if (pairs.length > 0 && !app.anyCloud(allPaths)) {
                        app.pushUndo({ kind: "moveBack", pairs: pairs,
                            labelPt: "mover " + pairs.length + (pairs.length === 1 ? " item" : " itens"),
                            labelEn: "move " + pairs.length + (pairs.length === 1 ? " item" : " items") });
                    }
                }
            }
            transferHideTimer.restart();
        } else if (ev.event === "error") {
            app.transferState = "error";
            app.mtpOpenPending = false;
            app.errorMessage = ev.error || "";
        }
    }

    function cancelTransfer() {
        if (app.transferState !== "running" && app.transferState !== "paused") {
            app.transferState = "idle";
            return;
        }
        app.transferCancelled = true;
        app.mtpOpenPending = false;
        var partial = app.transferDest;
        if (app.transferState === "paused") transferProc.signal(18);
        transferProc.running = false;
        if (partial !== "") {
            cleanupProc.command = [app.backendBin, "--delete", partial];
            cleanupProc.running = true;
        }
        app.transferState = "idle";
    }

    function togglePauseTransfer() {
        if (app.transferState === "running") {
            transferProc.signal(19);
            app.transferState = "paused";
        } else if (app.transferState === "paused") {
            transferProc.signal(18);
            app.transferState = "running";
        }
    }

    // Histórico de navegação (só em memória, por painel) para o botão Voltar
    property var backStack: []
    property var rightBackStack: []
    function pushHistory(right, from, to) {
        if (!from || from === to) return;
        var st = (right ? app.rightBackStack : app.backStack).slice();
        if (st.length > 0 && st[st.length - 1] === from) return;
        st.push(from);
        if (st.length > 100) st.shift();
        if (right) app.rightBackStack = st; else app.backStack = st;
    }
    function goBack(right) {
        var st = (right ? app.rightBackStack : app.backStack).slice();
        if (st.length === 0) return;
        var target = st.pop();
        if (right) app.rightBackStack = st; else app.backStack = st;
        if (right) app.loadRightFolder(target, true); else app.loadFolder(target, true);
    }
    function goBackAnyPane() {
        if (app.mtpActive) { app.mtpUp(); return; }
        app.goBack(app.isSplit && app.activePane === "right");
    }

    function loadFolder(path, fromBack) {
        if (!fromBack) app.pushHistory(false, app.currentPath, path);
        if (app.dedicatedView) app.viewMode = "list";
        app.resetSearch("left");
        if (listProc.running) {
            listProc.running = false;
        }
        var cmd = [app.backendBin, "--list-json", path];
        if (app.showHidden) {
            cmd.push("--hidden");
        }
        listProc.command = cmd;
        listProc.running = true;
    }

    function loadRightFolder(path, fromBack) {
        if (!fromBack) app.pushHistory(true, app.rightPath, path);
        app.resetSearch("right");
        if (rightListProc.running) {
            rightListProc.running = false;
        }
        var cmd = [app.backendBin, "--list-json", path];
        if (app.showHidden) {
            cmd.push("--hidden");
        }
        rightListProc.command = cmd;
        rightListProc.running = true;
    }

    function navigateUp() {
        if (app.mtpActive) { app.mtpUp(); return; }
        var p = (app.isSplit && app.activePane === "right") ? app.rightPath : app.currentPath;
        var parts = p.split("/").filter(function(s) { return s.length > 0; });
        if (parts.length > 0) {
            parts.pop();
            var upPath = "/" + parts.join("/");
            if (app.isSplit && app.activePane === "right") {
                app.loadRightFolder(upPath);
            } else {
                app.loadFolder(upPath);
            }
        }
    }

    // Renomear em lote (F2/menu com 2+ selecionados): nunca em nuvem/SSH/MTP nem lixeira/telas dedicadas
    property bool showBatchRenameModal: false
    property var batchRenamePaths: []
    function selectionHasCloud() {
        var items = app.selectedItems();
        for (var i = 0; i < items.length; i++) if (app.isCloudPath(items[i].path)) return true;
        return false;
    }
    readonly property bool batchRenameAvailable: !app.mtpActive && app.viewMode !== "trash" && app.viewMode !== "kde" && app.viewMode !== "dash"
        && app.activeSelectedCount >= 2 && !app.selectionHasCloud()
    function tryBatchRename(clicked) {
        if (!app.batchRenameAvailable) return false;
        var items = app.selectedItems();
        if (items.length < 2) return false;
        if (clicked && clicked.path) {
            var inside = false;
            for (var i = 0; i < items.length; i++) if (items[i].path === clicked.path) inside = true;
            if (!inside) return false;
        }
        app.batchRenamePaths = items.map(function(it) { return it.path; });
        app.showBatchRenameModal = true;
        batchRenameModal.open();
        return true;
    }
    function requestRename(item) {
        if (app.pickerMode) return;
        if (app.tryBatchRename(item)) return;
        app.startRename(item);
    }
    function cancelBatchRename() {
        app.showBatchRenameModal = false;
        app.forceActiveFocus();
    }
    function onBatchRenameApplied(renamed) {
        app.showBatchRenameModal = false;
        app.forceActiveFocus();
        if (!renamed || renamed.length === 0) { app.refreshPanes(); return; }
        var newPaths = renamed.map(function(r) { return r.to; });
        app.pendingSelectPaths = newPaths.slice();
        if (!app.anyCloud(newPaths)) {
            app.pushUndo({
                kind: "batch",
                pairs: renamed.map(function(r) { return [r.from, r.to]; }),
                labelPt: "renomear " + renamed.length + " itens",
                labelEn: "rename " + renamed.length + " items"
            });
        }
        app.refreshPanes();
    }

    // Criar atalho (symlink) na pasta do painel em foco, a partir do Painel de Detalhes
    property string shortcutTarget: ""
    property string shortcutDir: ""
    property string shortcutBase: ""
    property int shortcutAttempt: 0
    function createShortcut(path) {
        if (!path || app.mtpActive || app.viewMode === "trash" || app.viewMode === "kde" || app.viewMode === "dash") return;
        app.shortcutTarget = path;
        app.shortcutDir = (app.isSplit && app.activePane === "right") ? app.rightPath : app.currentPath;
        app.shortcutBase = path.substring(path.lastIndexOf("/") + 1);
        app.shortcutAttempt = 1;
        app.runShortcutAttempt();
    }
    function shortcutNameFor(attempt) {
        if (app.isPt) return attempt === 1 ? app.shortcutBase + " (atalho)" : app.shortcutBase + " (atalho " + attempt + ")";
        return attempt === 1 ? app.shortcutBase + " (link)" : app.shortcutBase + " (link " + attempt + ")";
    }
    function runShortcutAttempt() {
        if (shortcutProc.running) shortcutProc.running = false;
        shortcutProc.command = [app.backendBin, "--symlink", app.shortcutTarget, app.shortcutDir, app.shortcutNameFor(app.shortcutAttempt)];
        shortcutProc.running = true;
    }
    function finishShortcutOk(path) {
        app.shortcutTarget = "";
        app.shortcutAttempt = 0;
        app.pendingSelectPaths = [path];
        app.refreshPanes();
    }
    function finishShortcutErr(message) {
        app.shortcutTarget = "";
        app.shortcutAttempt = 0;
        app.errorMessage = message;
        app.notify(message);
    }
    Process {
        id: shortcutProc
        stdout: StdioCollector {
            onStreamFinished: {
                var target = app.shortcutTarget;
                try {
                    var data = JSON.parse(this.text || "{}");
                    if (data.ok && data.path) {
                        app.finishShortcutOk(data.path);
                        return;
                    }
                    var msg = data.error || (app.isPt ? "Não foi possível criar o atalho." : "Could not create the shortcut.");
                    var exists = msg.toLowerCase().indexOf("exist") !== -1;
                    if (exists && target !== "" && app.shortcutAttempt < 20) {
                        app.shortcutAttempt++;
                        app.runShortcutAttempt();
                        return;
                    }
                    app.finishShortcutErr(msg);
                } catch (e) {
                    app.finishShortcutErr(app.isPt ? "Não foi possível criar o atalho." : "Could not create the shortcut.");
                }
            }
        }
    }

    function startRename(item) {
        if (item === null && app.mtpActive) { app.startMtpRename(); return; }
        app.renameIsMtp = false;
        if (!item) {
            item = (app.isSplit && app.activePane === "right") ? app.rightSelectedItem : app.selectedItem;
        }
        if (!item) return;
        app.renameTargetItem = item;
        app.showRenameModal = true;
        renameModal.open(item);
    }

    function submitRename(newName) {
        if (app.renameIsMtp) {
            var t = app.renameTargetItem;
            app.renameIsMtp = false;
            app.showRenameModal = false;
            app.renameTargetItem = null;
            app.forceActiveFocus();
            if (t && newName && newName.trim() !== "" && newName.trim() !== t.name) {
                mtpRenameProc.command = [app.backendBin, "--mtp-rename", app.mtpDevice, app.mtpStorageId(), t.path, newName.trim()];
                mtpRenameProc.running = true;
            }
            return;
        }
        if (!app.renameTargetItem || !newName || newName.trim() === "" || newName === app.renameTargetItem.name) {
            app.showRenameModal = false;
            app.renameTargetItem = null;
            app.forceActiveFocus();
            return;
        }
        var renamedDir = app.renameTargetItem.path.substring(0, app.renameTargetItem.path.lastIndexOf("/")) || "/";
        var newPath = (renamedDir === "/" ? "" : renamedDir) + "/" + newName.trim();
        app.pendingSelectPaths = [newPath];
        // Processo próprio do renomear: só entra na pilha de desfazer depois do sucesso
        app.renameUndoPending = app.isCloudPath(newPath) ? null : {
            kind: "rename", oldPath: app.renameTargetItem.path, newPath: newPath,
            labelPt: "renomear \"" + app.renameTargetItem.name + "\"",
            labelEn: "rename \"" + app.renameTargetItem.name + "\""
        };
        renameProc.command = [app.backendBin, "--rename", app.renameTargetItem.path, newName.trim()];
        renameProc.running = true;
        app.showRenameModal = false;
        app.renameTargetItem = null;
        app.forceActiveFocus();
    }

    // Campo de busca de um painel: no split cada um tem o seu; na visão única é o da Titlebar
    function searchFieldFor(pane) {
        if (pane === "right") return paneBSearch;
        return app.isSplit ? paneASearch : titlebar;
    }

    function blurPaneSearch() {
        if (!app.anySearchFocused) return;
        paneASearch.blur();
        paneBSearch.blur();
        app.forceActiveFocus();
    }

    // Limpar o campo dispara searchCleared, que zera o estado e refiltra
    function resetSearch(pane) {
        var field = app.searchFieldFor(pane);
        if (field) field.clearSearch();
    }

    function searchFiles(pane, query) {
        var right = pane === "right";
        var q = (query || "").trim();
        var proc = right ? rightSearchProc : searchProc;
        proc.running = false;

        if (right) {
            app.rightSearchQuery = q;
            app.rightIsSearching = q !== "";
            if (q === "") app.rightCategoryFilter = "all";
        } else {
            if (q !== "" && app.viewMode === "kde") app.viewMode = "list";
            app.activeSearchQuery = q;
            app.isSearching = q !== "";
            if (q === "") app.activeCategoryFilter = "all";
            // Visão MTP: o filtro é feito na própria lista do celular (MtpBrowser), sem busca no disco local
            if (app.viewMode === "mtp") return;
        }

        if (q !== "" && (right ? app.rightSearchScope : app.searchScope) === "all") {
            if (right) app.rightRawEntries = []; else app.rawEntries = [];
            proc.command = [app.backendBin, "--search-json", right ? app.rightPath : app.currentPath, q];
            proc.running = true;
        }
        app.filterAndDisplayEntries(pane);
    }

    function setSearchScope(pane, scope) {
        if (pane === "right") {
            app.rightSearchScope = scope;
            app.searchFiles(pane, app.rightSearchQuery);
        } else {
            app.searchScope = scope;
            app.searchFiles(pane, app.activeSearchQuery);
        }
    }

    function setCategoryFilter(pane, category) {
        if (pane === "right") app.rightCategoryFilter = category;
        else app.activeCategoryFilter = category;
        app.filterAndDisplayEntries(pane);
    }

    function setViewMode(pane, mode) {
        if (pane === "right") app.rightViewMode = mode;
        else if (!app.dedicatedView) app.viewMode = mode;
    }

    function setSortField(pane, field) {
        if (pane === "right") app.rightSortField = field; else app.sortField = field;
        app.filterAndDisplayEntries(pane);
    }

    function setSortDirection(pane, direction) {
        if (pane === "right") app.rightSortDirection = direction; else app.sortDirection = direction;
        app.filterAndDisplayEntries(pane);
    }

    // Clique no cabeçalho de coluna: mesma coluna inverte, outra começa crescente
    function sortByHeader(pane, field) {
        var right = pane === "right";
        if ((right ? app.rightSortField : app.sortField) === field) {
            app.setSortDirection(pane, (right ? app.rightSortDirection : app.sortDirection) === "asc" ? "desc" : "asc");
        } else {
            if (right) app.rightSortDirection = "asc"; else app.sortDirection = "asc";
            app.setSortField(pane, field);
        }
    }

    function toggleGroup(pane) {
        if (pane === "right") app.rightGroupByType = !app.rightGroupByType;
        else app.groupByType = !app.groupByType;
        app.filterAndDisplayEntries(pane);
    }

    function openSortMenu(pane, x, y) {
        app.sortMenuPane = pane;
        sortMenu.show(x, y);
    }

    function toggleSplit() {
        // As buscas não passam de um modo para o outro
        app.resetSearch("left");
        app.resetSearch("right");
        if (app.isSplit && app.splitClosing) {
            // Reabrir durante a saída só cancela o fechamento
            app.splitClosing = false;
            splitCloseTimer.stop();
            app.forceActiveFocus();
            return;
        }
        if (app.isSplit) {
            app.splitClosing = true;
            app.activePane = "left";
            splitCloseTimer.restart();
            app.forceActiveFocus();
            return;
        }
        app.isSplit = true;
        if (app.folderRightEntries.length === 0) {
            // Painel direito novo começa com a visualização do esquerdo
            app.rightViewMode = app.viewMode === "grid" ? "grid" : "list";
            app.rightSortField = app.sortField;
            app.rightSortDirection = app.sortDirection;
            app.rightGroupByType = app.groupByType;
            app.loadRightFolder(app.currentPath);
        }
        app.forceActiveFocus();
    }

    // Mesmas regras do backend (NameMatcher em search.rs): `re:<padrão>` = regex,
    // com `*` ou `?` = glob do nome inteiro (`*.pdf`), senão trecho do nome.
    // Padrão inválido não casa nada.
    function makeNameMatcher(raw) {
        var q = (raw || "").trim();
        if (q === "") return function(name) { return true; };
        var re = null;
        try {
            if (q.indexOf("re:") === 0) {
                var pat = q.slice(3);
                if (pat === "") return function(name) { return false; };
                re = new RegExp(pat, "i");
            } else if (q.indexOf("*") !== -1 || q.indexOf("?") !== -1) {
                var src = "";
                for (var i = 0; i < q.length; i++) {
                    var c = q[i];
                    if (c === "*") src += ".*";
                    else if (c === "?") src += ".";
                    else src += c.replace(/[.*+?^${}()|[\]\\\/-]/g, "\\$&");
                }
                re = new RegExp("^" + src + "$", "i");
            }
        } catch (e) {
            return function(name) { return false; };
        }
        if (re) return function(name) { return re.test(name || ""); };
        var lower = q.toLowerCase();
        return function(name) { return (name || "").toLowerCase().indexOf(lower) !== -1; };
    }

    function filterAndDisplayEntries(pane) {
        var right = pane === "right";
        var searchText = right ? app.rightSearchQuery : app.activeSearchQuery;
        var category = right ? app.rightCategoryFilter : app.activeCategoryFilter;
        var recursive = (right ? app.rightSearchScope : app.searchScope) === "all";
        var grouped = right ? app.rightGroupByType : app.groupByType;
        var field = right ? app.rightSortField : app.sortField;
        var direction = right ? app.rightSortDirection : app.sortDirection;
        var counts = { all: 0, audio: 0, image: 0, doc: 0, folder: 0, code: 0 };
        var filtered = [];
        var query = (searchText || "").trim().toLowerCase();
        var nameMatches = app.makeNameMatcher(searchText);

        var sourceList = (recursive && query !== "")
            ? (right ? app.rightRawEntries : app.rawEntries)
            : (right ? app.folderRightEntries : app.folderEntries);

        for (var i = 0; i < sourceList.length; i++) {
            var item = Object.assign({}, sourceList[i]);

            var matchQuery = true;
            if (query.length > 0) {
                matchQuery = nameMatches(item.name);
            }

            if (!matchQuery) continue;
            if (!app.pickerMatches(item)) continue;

            counts.all++;

            if (item.is_dir) {
                counts.folder++;
                item.section_label = app.isPt ? "PASTAS_" : "FOLDERS_";
                item.kind_priority = 0;
            } else if (item.kind === "image") {
                counts.image++;
                item.section_label = app.isPt ? "IMAGENS_" : "IMAGES_";
                item.kind_priority = 1;
            } else if (item.kind === "document") {
                counts.doc++;
                item.section_label = app.isPt ? "DOCUMENTOS_" : "DOCUMENTS_";
                item.kind_priority = 2;
            } else if (item.kind === "audio") {
                counts.audio++;
                item.section_label = app.isPt ? "ÁUDIO_" : "AUDIO_";
                item.kind_priority = 3;
            } else if (item.kind === "video") {
                item.section_label = app.isPt ? "VÍDEOS_" : "VIDEOS_";
                item.kind_priority = 4;
            } else if (item.kind === "code") {
                counts.code++;
                item.section_label = app.isPt ? "CÓDIGO_" : "CODE_";
                item.kind_priority = 5;
            } else if (item.kind === "archive") {
                item.section_label = app.isPt ? "ARQUIVOS_" : "ARCHIVES_";
                item.kind_priority = 6;
            } else {
                item.section_label = app.isPt ? "OUTROS_" : "OTHER_";
                item.kind_priority = 7;
            }

            var matchCat = true;
            if (category === "audio") matchCat = item.kind === "audio";
            else if (category === "image") matchCat = item.kind === "image";
            else if (category === "doc") matchCat = item.kind === "document";
            else if (category === "folder") matchCat = item.is_dir;
            else if (category === "code") matchCat = item.kind === "code";

            if (matchCat) {
                filtered.push(item);
            }
        }

        // Ordenação Dinâmica (Nome, Tipo, Modificado, Tamanho / Asc, Desc)
        filtered.sort(function(a, b) {
            if (grouped) {
                if (a.kind_priority !== b.kind_priority) {
                    return a.kind_priority - b.kind_priority;
                }
            } else {
                // Pastas sempre no topo
                if (a.is_dir !== b.is_dir) {
                    return b.is_dir ? 1 : -1;
                }
            }

            var cmp = 0;
            if (field === "type") {
                var ka = a.kind || "";
                var kb = b.kind || "";
                cmp = ka.localeCompare(kb);
                if (cmp === 0) cmp = a.name.localeCompare(b.name);
            } else if (field === "modified") {
                cmp = (a.modified_timestamp || 0) - (b.modified_timestamp || 0);
            } else if (field === "size") {
                cmp = (a.size_bytes || 0) - (b.size_bytes || 0);
            } else {
                cmp = a.name.localeCompare(b.name);
            }

            return direction === "desc" ? -cmp : cmp;
        });

        if (right) {
            app.rightCategoryCounts = counts;
            app.rightEntries = filtered;
        } else {
            app.categoryCounts = counts;
            app.currentEntries = filtered;
        }

        // Auto-seleciona primeiro item filtrado quando houver busca ativa
        if (query.length > 0 && filtered.length > 0) {
            var current = right ? app.rightSelectedItem : app.selectedItem;
            if (!current || app.indexOfPath(filtered, current.path) < 0) {
                app.setSelection(pane, [filtered[0].path], filtered[0]);
                app.selectionAnchor = filtered[0].path;
            }
        } else if (filtered.length === 0) {
            app.setSelection(pane, [], null);
        }
    }

    // Colunas da grade (cada célula tem 184px; margens de 24px)
    function gridColumns() {
        var w = app.isSplit ? ((app.activePane === "right") ? splitFileListB.width : splitFileListA.width) : fileList.width;
        return Math.max(1, Math.floor((w - 48) / 184));
    }

    function selectNextItem(delta, extend) {
        var isRight = (app.isSplit && app.activePane === "right");
        var list = isRight ? app.rightEntries : app.currentEntries;
        if (!list || list.length === 0) return;

        var currentSel = isRight ? app.rightSelectedItem : app.selectedItem;
        var curIdx = -1;
        if (currentSel) {
            for (var i = 0; i < list.length; i++) {
                if (list[i].path === currentSel.path) {
                    curIdx = i;
                    break;
                }
            }
        }

        var nextIdx = curIdx < 0 ? (delta > 0 ? 0 : list.length - 1) : curIdx + delta;
        if (nextIdx < 0) nextIdx = 0;
        if (nextIdx >= list.length) nextIdx = list.length - 1;

        var pane = isRight ? "right" : "left";
        var target = list[nextIdx];
        if (extend && app.selectionAnchor !== "" && app.indexOfPath(list, app.selectionAnchor) >= 0) {
            app.setSelection(pane, app.rangePaths(list, app.selectionAnchor, target.path), target);
        } else {
            app.setSelection(pane, [target.path], target);
            app.selectionAnchor = target.path;
        }
    }

    function handleKeyPress(event) {
        if (app.showDeleteModal || app.showAppearance || app.showConfirmModal) return;

        // Esc fecha menus flutuantes abertos
        if (event.key === Qt.Key_Escape && (sortMenu.visible || contextMenu.visible)) {
            sortMenu.hide();
            contextMenu.hide();
            event.accepted = true;
            return;
        }

        // Prévia rápida: o próprio modal trata Espaço, Esc, setas e Enter
        if (app.showQuickPreview) {
            if (event.key === Qt.Key_Escape || event.key === Qt.Key_Space) {
                app.closeQuickPreview();
                event.accepted = true;
            }
            return;
        }

        // Renomear em lote: o próprio modal trata Esc e Enter
        if (app.showBatchRenameModal) {
            if (event.key === Qt.Key_Escape) {
                app.cancelBatchRename();
                event.accepted = true;
            }
            return;
        }

        // Modal copiar/mover: o próprio modal trata C, M e Esc
        if (app.showDropModal) {
            if (event.key === Qt.Key_Escape) {
                app.closeDropModal();
                event.accepted = true;
            }
            return;
        }

        // Modal "Outro aplicativo…": o campo de busca cuida das teclas
        if (app.showOpenWithModal) {
            if (event.key === Qt.Key_Escape) {
                app.closeOpenWithModal();
                event.accepted = true;
            }
            return;
        }

        if (app.showConnectModal) {
            if (event.key === Qt.Key_Escape) {
                app.showConnectModal = false;
                app.forceActiveFocus();
                event.accepted = true;
            }
            return;
        }

        // Se estiver com modal de renomear aberto, deixa o modal cuidar das teclas
        if (app.showRenameModal) {
            if (event.key === Qt.Key_Escape) {
                app.showRenameModal = false;
                app.renameTargetItem = null;
                app.forceActiveFocus();
                event.accepted = true;
            }
            return;
        }

        // Se a busca estiver com foco, não intercepta atalhos de texto
        if (app.anySearchFocused) {
            if (event.key === Qt.Key_Escape) {
                app.resetSearch(app.focusedPane);
                app.forceActiveFocus();
                event.accepted = true;
            }
            return;
        }

        var isCtrl = (event.modifiers & Qt.ControlModifier) !== 0;
        var isAlt = (event.modifiers & Qt.AltModifier) !== 0;
        var isShift = (event.modifiers & Qt.ShiftModifier) !== 0;

        // --- ATALHOS BÁSICOS COM CTRL ---
        if (isCtrl && !isAlt) {
            // Ctrl+Shift+N: Nova pasta
            if (isShift && event.key === Qt.Key_N) {
                app.createNewFolder();
                event.accepted = true;
                return;
            }
            // Ctrl+Shift+C: copiar a localização (caminho) em texto
            if (isShift && event.key === Qt.Key_C) {
                app.copyPath(null);
                event.accepted = true;
                return;
            }
            // Ctrl+C: Copiar
            if (event.key === Qt.Key_C) {
                app.copyItem(null);
                event.accepted = true;
                return;
            }
            // Ctrl+X: Recortar
            if (event.key === Qt.Key_X) {
                app.cutItem(null);
                event.accepted = true;
                return;
            }
            // Ctrl+V: Colar
            if (event.key === Qt.Key_V) {
                app.pasteItem();
                event.accepted = true;
                return;
            }
            // Ctrl+A: Selecionar primeiro/todos
            if (event.key === Qt.Key_A) {
                app.selectAll();
                event.accepted = true;
                return;
            }
            // Ctrl+F: Focar busca
            if (event.key === Qt.Key_F) {
                app.searchFieldFor(app.focusedPane).focusSearch();
                event.accepted = true;
                return;
            }
            // Ctrl+H: Alternar arquivos ocultos
            if (event.key === Qt.Key_H) {
                app.showHidden = !app.showHidden;
                app.loadFolder(app.currentPath);
                event.accepted = true;
                return;
            }
            // Ctrl+R: Recarregar pasta
            if (event.key === Qt.Key_R) {
                if (app.mtpActive) {
                    app.loadMtpLevel();
                } else if (app.isSplit && app.activePane === "right") {
                    app.loadRightFolder(app.rightPath);
                } else {
                    app.loadFolder(app.currentPath);
                }
                event.accepted = true;
                return;
            }
            // Ctrl+T: Nova aba
            if (event.key === Qt.Key_T) {
                app.openNewTab(app.currentPath);
                event.accepted = true;
                return;
            }
            // Ctrl+W: Fechar aba
            if (event.key === Qt.Key_W) {
                app.closeTab(app.activeTabIndex);
                event.accepted = true;
                return;
            }
            // Ctrl+Home: Painel inicial
            if (event.key === Qt.Key_Home) {
                app.openDashboard();
                event.accepted = true;
                return;
            }
            // Ctrl+I: Detalhes
            if (event.key === Qt.Key_I) {
                app.showDetails = !app.showDetails;
                event.accepted = true;
                return;
            }
            return;
        }

        // --- ATALHOS COM ALT ---
        if (isAlt && !isCtrl) {
            // Alt+Left: Voltar no histórico
            if (event.key === Qt.Key_Left) {
                app.goBackAnyPane();
                event.accepted = true;
                return;
            }
            // Alt+Up: Subir nível de pasta
            if (event.key === Qt.Key_Up) {
                app.navigateUp();
                event.accepted = true;
                return;
            }
            // Alt+Enter / Alt+Return: Detalhes
            if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                app.showDetails = !app.showDetails;
                event.accepted = true;
                return;
            }
            return;
        }

        // --- TECLAS FUNCIONAIS E DE NAVEGAÇÃO ---
        // F7: Nova pasta
        if (event.key === Qt.Key_F7) {
            app.createNewFolder();
            event.accepted = true;
            return;
        }

        // --- TECLAS FUNCIONAIS E DE NAVEGAÇÃO ---
        // F2: Renomear (2+ selecionados: renomear em lote)
        if (event.key === Qt.Key_F2) {
            if (app.mtpActive) { app.startMtpRename(); event.accepted = true; return; }
            var itemToRename = (app.isSplit && app.activePane === "right") ? app.rightSelectedItem : app.selectedItem;
            app.requestRename(itemToRename);
            event.accepted = true;
            return;
        }

        // F3: Split View
        if (event.key === Qt.Key_F3) {
            app.toggleSplit();
            event.accepted = true;
            return;
        }

        // F5: Recarregar
        if (event.key === Qt.Key_F5) {
            if (app.mtpActive) {
                app.loadMtpLevel();
            } else if (app.isSplit && app.activePane === "right") {
                app.loadRightFolder(app.rightPath);
            } else {
                app.loadFolder(app.currentPath);
            }
            event.accepted = true;
            return;
        }

        // Delete: confirmar e mover para lixeira (Shift+Delete: exclusão permanente)
        if (event.key === Qt.Key_Delete) {
            if (app.mtpActive && app.mtpSelected.length > 0) {
                app.requestMtpDelete();
                event.accepted = true;
                return;
            }
            if (app.selectedItems().length > 0) {
                app.requestDelete(null, isShift);
                event.accepted = true;
                return;
            }
        }

        var searchField = app.searchFieldFor(app.focusedPane);

        // Backspace: Subir nível de pasta se não estiver buscando
        if (event.key === Qt.Key_Backspace) {
            if (searchField.searchQuery.length > 0) {
                var newText = searchField.searchQuery.slice(0, -1);
                searchField.searchQuery = newText;
                if (newText.length === 0) {
                    searchField.clearSearch();
                }
                event.accepted = true;
                return;
            } else {
                app.navigateUp();
                event.accepted = true;
                return;
            }
        }

        // Escape: cancelar transferência, limpar busca ou desmarcar
        if (event.key === Qt.Key_Escape) {
            if (app.transferState === "running" || app.transferState === "paused") {
                app.cancelTransfer();
                event.accepted = true;
                return;
            }
            if (searchField.searchQuery.length > 0) {
                app.resetSearch(app.focusedPane);
                event.accepted = true;
                return;
            }
            if (app.pickerMode) {
                app.pickerCancel();
                event.accepted = true;
                return;
            }
        }

        // Celular: Enter abre, setas e Home/End navegam pela lista mostrada
        if (app.mtpActive) {
            if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) { app.mtpOpenSelected(); event.accepted = true; return; }
            var mtpGridMode = app.mtpGrid;
            var cols = Math.max(1, Math.floor(((app.isSplit ? splitFileListA.width : fileList.width) - 48) / 184));
            if (event.key === Qt.Key_Down) { app.mtpMove(mtpGridMode ? cols : 1, isShift); event.accepted = true; return; }
            if (event.key === Qt.Key_Up) { app.mtpMove(mtpGridMode ? -cols : -1, isShift); event.accepted = true; return; }
            if (mtpGridMode && event.key === Qt.Key_Right) { app.mtpMove(1, isShift); event.accepted = true; return; }
            if (mtpGridMode && event.key === Qt.Key_Left) { app.mtpMove(-1, isShift); event.accepted = true; return; }
            if (event.key === Qt.Key_Home) { app.mtpMove(-100000, isShift); event.accepted = true; return; }
            if (event.key === Qt.Key_End) { app.mtpMove(100000, isShift); event.accepted = true; return; }
        }

        // Return / Enter: Abrir item selecionado
        if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            var sel = (app.isSplit && app.activePane === "right") ? app.rightSelectedItem : app.selectedItem;
            if (app.pickerMode && sel && !sel.is_dir) {
                // No seletor, Enter num arquivo confirma a seleção (nunca abre o arquivo)
                if (app.pickerKind === "open") pickerBar.submit();
                event.accepted = true;
                return;
            }
            if (sel) {
                app.openItem(sel);
                event.accepted = true;
                return;
            }
        }

        // Navegação por setas (Cima / Baixo)
        var inGrid = app.focusedViewMode === "grid";
        if (event.key === Qt.Key_Down) {
            app.selectNextItem(inGrid ? app.gridColumns() : 1, isShift);
            event.accepted = true;
            return;
        }
        if (event.key === Qt.Key_Up) {
            app.selectNextItem(inGrid ? -app.gridColumns() : -1, isShift);
            event.accepted = true;
            return;
        }
        if (inGrid && event.key === Qt.Key_Right) {
            app.selectNextItem(1, isShift);
            event.accepted = true;
            return;
        }
        if (inGrid && event.key === Qt.Key_Left) {
            app.selectNextItem(-1, isShift);
            event.accepted = true;
            return;
        }

        // Tecla Espaço (Space): com item selecionado e busca vazia abre a prévia rápida;
        // sem seleção mantém o comportamento atual (alternar o Painel de Detalhes)
        if (event.key === Qt.Key_Space && searchField.searchQuery.length === 0) {
            var spaceItem = app.activeSelectedItem;
            if (spaceItem && !app.mtpActive && app.viewMode !== "trash" && app.viewMode !== "kde" && app.viewMode !== "dash") {
                app.openQuickPreview(spaceItem);
            } else {
                app.showDetails = !app.showDetails;
            }
            event.accepted = true;
            return;
        }

        // Teclas com caracteres imprimíveis iniciam o filtro imediato na pasta ("Type-ahead find")
        if (!isCtrl && !isAlt && event.text && event.text.length > 0) {
            var chCode = event.text.charCodeAt(0);
            if (chCode >= 32) {
                searchField.appendSearchChar(event.text);
                event.accepted = true;
                return;
            }
        }
    }

    // Abrir arquivo: o backend avisa quando ele pode executar código (script, programa, lançador)
    property string pendingOpenPath: ""
    property bool showConfirmModal: false

    Process {
        id: openProc
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    var data = JSON.parse(this.text);
                    if (data.needs_confirm) {
                        var reasons = {
                            launcher: app.isPt ? "um lançador de aplicativo (.desktop)" : "an application launcher (.desktop)",
                            script: app.isPt ? "um script" : "a script",
                            program: app.isPt ? "um programa executável" : "an executable program"
                        };
                        confirmModal.kicker = app.isPt ? "ARQUIVO EXECUTÁVEL_" : "EXECUTABLE FILE_";
                        confirmModal.title = app.isPt ? "Abrir este arquivo?" : "Open this file?";
                        confirmModal.message = (app.isPt ? "Este arquivo parece ser " : "This file looks like ") + (reasons[data.reason] || reasons.program)
                            + (app.isPt ? ". Abri-lo pode executar código com as suas permissões. Só continue se você confia em quem o enviou." : ". Opening it may run code with your permissions. Only continue if you trust its source.");
                        confirmModal.detail = app.pendingOpenPath;
                        confirmModal.confirmLabel = app.isPt ? "Abrir mesmo assim" : "Open anyway";
                        app.showConfirmModal = true;
                        confirmModal.open();
                    } else if (data.ok === false && data.error) {
                        app.errorMessage = data.error;
                    }
                } catch (e) {}
            }
        }
    }

    // Abrir com…: lista os aplicativos do tipo (preenche o submenu do menu de contexto) e abre com o escolhido
    Process {
        id: openWithListProc
        stdout: StdioCollector {
            onStreamFinished: {
                var apps = [];
                var data = null;
                try {
                    data = JSON.parse(this.text);
                    if (data.ok && data.apps) apps = data.apps;
                } catch (e) {}
                contextMenu.openWithExt = (data && data.ext) ? data.ext : "";
                contextMenu.openWithCanRemember = !!(data && data.can_remember);
                contextMenu.openWithKappaDefault = (data && data.kappa_default) ? data.kappa_default : "";
                contextMenu.openWithApps = apps;
                contextMenu.openWithLoading = false;
            }
        }
    }

    Process {
        id: openWithAllProc
        stdout: StdioCollector {
            onStreamFinished: {
                var apps = [];
                var data = null;
                try {
                    data = JSON.parse(this.text);
                    if (data.ok && data.apps) apps = data.apps;
                } catch (e) {}
                openWithModal.ext = (data && data.ext) ? data.ext : "";
                openWithModal.canRemember = !!(data && data.can_remember);
                openWithModal.apps = apps;
                openWithModal.loading = false;
            }
        }
    }

    Process {
        id: openWithProc
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    var data = JSON.parse(this.text);
                    if (data.ok === false && data.error) app.errorMessage = data.error;
                } catch (e) {}
            }
        }
    }

    function listOpenWith(item) {
        if (!item || !item.path) { contextMenu.openWithLoading = false; return; }
        openWithListProc.running = false;
        openWithListProc.command = [app.backendBin, "--open-with-json", item.path];
        openWithListProc.running = true;
    }

    function openWithOther(item) {
        if (!item || !item.path) return;
        app.openWithTarget = item;
        app.showOpenWithModal = true;
        openWithModal.open(item);
        openWithAllProc.running = false;
        openWithAllProc.command = [app.backendBin, "--open-with-json", item.path, "--all"];
        openWithAllProc.running = true;
    }

    function closeOpenWithModal() {
        app.showOpenWithModal = false;
        app.openWithTarget = null;
        app.forceActiveFocus();
    }

    // remember: grava o app como padrão do Kappa para a extensão (o backend recusa scripts e executáveis)
    function openItemWith(item, appId, remember) {
        if (!item || !item.path) return;
        var cmd = [app.backendBin, "--open-with", appId, item.path];
        if (remember) cmd.push("--remember");
        openWithProc.running = false;
        openWithProc.command = cmd;
        openWithProc.running = true;
    }

    function forgetOpenDefault(item) {
        if (!item || !item.path) return;
        openWithProc.running = false;
        openWithProc.command = [app.backendBin, "--open-default-forget", item.path];
        openWithProc.running = true;
    }

    function confirmOpen() {
        var path = app.pendingOpenPath;
        confirmModal.close();
        app.showConfirmModal = false;
        app.forceActiveFocus();
        if (path === "") return;
        openProc.command = [app.backendBin, "--open", path, "--confirmed"];
        openProc.running = true;
    }

    function cancelOpen() {
        app.pickerOverwritePath = "";
        confirmModal.close();
        app.showConfirmModal = false;
        app.pendingOpenPath = "";
        app.forceActiveFocus();
    }

    function openItem(item) {
        if (item.is_dir) {
            if (app.isSplit && app.activePane === "right") {
                loadRightFolder(item.path);
            } else {
                loadFolder(item.path);
            }
        } else if (app.pickerMode) {
            if (app.pickerKind === "open" && !app.dedicatedView && app.pickerMatches(item)) app.pickerReply([item.path]);
        } else {
            app.pendingOpenPath = item.path;
            openProc.command = [app.backendBin, "--open", item.path];
            openProc.running = true;
        }
    }

    function openNewTab(path) {
        var parts = path.split("/").filter(function(s) { return s.length > 0; });
        var title = parts.length > 0 ? parts[parts.length - 1] : (app.isPt ? "Pasta" : "Folder");
        var newTabs = app.tabs.slice();
        newTabs.push({ id: Date.now(), title: title, path: path });
        app.tabs = newTabs;
        app.activeTabIndex = newTabs.length - 1;
        loadFolder(path);
        app.backStack = [];
    }

    function closeTab(index) {
        if (app.tabs.length <= 1) return;
        var newTabs = app.tabs.slice();
        newTabs.splice(index, 1);
        app.tabs = newTabs;
        var newIndex = Math.min(app.activeTabIndex, newTabs.length - 1);
        app.activeTabIndex = newIndex;
        loadFolder(newTabs[newIndex].path);
        app.backStack = [];
    }

    function openTerminalAt(path) {
        var dir = path;
        for (var i = 0; i < app.currentEntries.length; i++) {
            if (app.currentEntries[i].path === path && !app.currentEntries[i].is_dir) {
                dir = app.currentPath;
                break;
            }
        }
        // Abre o terminal preferido ($TERMINAL ou o primeiro disponível) já na pasta
        actionProc.command = ["sh", "-c", 'cd "$1" || exit 1; for t in "$TERMINAL" ghostty kitty alacritty foot konsole xterm; do if [ -n "$t" ] && command -v "$t" >/dev/null 2>&1; then exec "$t"; fi; done', "sh", dir];
        actionProc.running = true;
    }

    // Processo de exclusão (lixeira ou permanente) com retorno JSON
    Process {
        id: deleteProc
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    var data = JSON.parse(this.text);
                    if (data && !data.ok && data.error) {
                        app.errorMessage = data.error;
                        app.deleteBatchFailed = true;
                    }
                } catch (e) {}
            }
        }
        onExited: {
            if (app.deleteQueue.length > 0) {
                app.runNextDelete();
            } else {
                // Lote terminado sem falha: entra na pilha de desfazer (só mandar para a lixeira)
                if (app.pendingTrashUndo && !app.deleteBatchFailed && !app.deleteQueuePermanent)
                    app.pushUndo(app.pendingTrashUndo);
                app.pendingTrashUndo = null;
                app.deleteBatchFailed = false;
                if (app.isSplit && app.activePane === "right") {
                    app.loadRightFolder(app.rightPath);
                } else {
                    app.loadFolder(app.currentPath);
                }
            }
        }
    }

    property var pendingTrashUndo: null
    property bool deleteBatchFailed: false
    property var deleteQueue: []
    property bool deleteQueuePermanent: false

    function runNextDelete() {
        var next = app.deleteQueue[0];
        app.deleteQueue = app.deleteQueue.slice(1);
        deleteProc.command = [app.backendBin, app.deleteQueuePermanent ? "--delete" : "--trash", next];
        deleteProc.running = true;
    }

    // Dentro de uma nuvem montada não existe lixeira do Kappa: a exclusão é sempre permanente (confirmada no modal)
    function isCloudPath(path) {
        for (var i = 0; i < app.cloudList.length; i++) {
            var base = app.cloudList[i].path;
            if (base && path.indexOf(base + "/") === 0) return true;
        }
        for (var j = 0; j < app.sshList.length; j++) {
            var sbase = app.sshList[j].path;
            if (sbase && path.indexOf(sbase + "/") === 0) return true;
        }
        return false;
    }

    // Exclusão no celular: sempre permanente, com o mesmo modal de confirmação
    property bool deleteIsMtp: false
    function requestMtpDelete() {
        var items = app.mtpSelectedItems();
        if (items.length === 0 || app.mtpBusy()) return;
        var targets = items.map(function(it) { return { name: it.name, path: app.mtpRelOf(it.name), is_dir: it.is_folder, size_bytes: it.size || 0 }; });
        app.deleteIsMtp = true;
        app.showDeleteModal = true;
        deleteModal.open(targets, true, false);
    }

    Process {
        id: mtpDeleteProc
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    var data = JSON.parse(this.text);
                    if (!data.ok) app.errorMessage = data.error || "";
                } catch (e) {
                    app.errorMessage = app.isPt ? "Resposta inválida do aparelho." : "Invalid response from the device.";
                }
                app.mtpSelected = [];
                app.loadMtpLevel(true);
            }
        }
    }

    function requestDelete(item, permanent) {
        if (app.pickerMode) return;
        app.deleteIsMtp = false;
        var targets = app.targetsFor(item);
        if (targets.length === 0) return;
        var cloud = false;
        for (var i = 0; i < targets.length; i++) if (app.isCloudPath(targets[i].path)) cloud = true;
        app.showDeleteModal = true;
        deleteModal.open(targets, !!permanent || cloud, cloud);
    }

    function confirmDelete() {
        if (app.deleteIsMtp) {
            var rels = deleteModal.targets.map(function(t) { return t.path; });
            app.deleteIsMtp = false;
            deleteModal.close();
            app.showDeleteModal = false;
            app.forceActiveFocus();
            if (rels.length > 0 && !mtpDeleteProc.running) {
                mtpDeleteProc.command = [app.backendBin, "--mtp-delete", app.mtpDevice, app.mtpStorageId()].concat(rels);
                mtpDeleteProc.running = true;
            }
            return;
        }
        var paths = [];
        for (var i = 0; i < deleteModal.targets.length; i++) paths.push(deleteModal.targets[i].path);
        // Desfazer da lixeira: guarda caminho + instante (antes da ação) para o --trash-restore-latest
        app.deleteBatchFailed = false;
        app.pendingTrashUndo = (!deleteModal.permanent && paths.length > 0) ? {
            kind: "restoreLatest",
            items: paths.map(function(p) { return { path: p, since: Math.floor(Date.now() / 1000) - 1 }; }),
            labelPt: "mover para a lixeira " + paths.length + (paths.length === 1 ? " item" : " itens"),
            labelEn: "trash " + paths.length + (paths.length === 1 ? " item" : " items")
        } : null;
        app.deleteQueuePermanent = deleteModal.permanent;
        app.deleteQueue = paths;
        deleteModal.close();
        app.showDeleteModal = false;
        app.forceActiveFocus();
        if (paths.length > 0 && !deleteProc.running) app.runNextDelete();
    }

    function cancelDelete() {
        app.deleteIsMtp = false;
        deleteModal.close();
        app.showDeleteModal = false;
        app.forceActiveFocus();
    }

    // Atalhos globais com contexto de janela (WindowShortcut)
    Shortcut {
        context: Qt.WindowShortcut
        sequence: "Ctrl+T"
        onActivated: app.openNewTab(app.currentPath)
    }

    Shortcut {
        context: Qt.WindowShortcut
        enabled: app.pickerMode
        sequences: [ "Ctrl+Return", "Ctrl+Enter" ]
        onActivated: pickerBar.submit()
    }

    Shortcut {
        context: Qt.WindowShortcut
        sequence: "Ctrl+W"
        onActivated: app.closeTab(app.activeTabIndex)
    }

    Shortcut {
        context: Qt.WindowShortcut
        sequence: "F3"
        onActivated: app.toggleSplit()
    }

    Shortcut {
        context: Qt.WindowShortcut
        sequence: "Ctrl+I"
        onActivated: app.showDetails = !app.showDetails
    }

    Shortcut {
        context: Qt.WindowShortcut
        sequence: "Alt+Return"
        onActivated: app.showDetails = !app.showDetails
    }

    Shortcut {
        context: Qt.WindowShortcut
        enabled: app.shortcutsEnabled
        sequences: [ StandardKey.Copy ]
        onActivated: app.copyItem(null)
    }

    Shortcut {
        context: Qt.WindowShortcut
        enabled: app.shortcutsEnabled
        // Não use StandardKey.Cut: no Linux ele inclui Shift+Del, que é a exclusão permanente
        sequence: "Ctrl+X"
        onActivated: app.cutItem(null)
    }

    Shortcut {
        context: Qt.WindowShortcut
        enabled: app.shortcutsEnabled
        sequences: [ StandardKey.Paste ]
        onActivated: {
            app.pasteItem();
        }
    }

    Shortcut {
        context: Qt.WindowShortcut
        enabled: app.shortcutsEnabled
        sequences: [ StandardKey.SelectAll ]
        onActivated: app.selectAll()
    }

    Shortcut {
        context: Qt.WindowShortcut
        enabled: app.shortcutsEnabled
        sequences: [ StandardKey.Undo ]
        onActivated: app.undoLast()
    }

    Shortcut {
        context: Qt.WindowShortcut
        sequence: "Ctrl+F"
        onActivated: app.searchFieldFor(app.focusedPane).focusSearch()
    }

    Shortcut {
        context: Qt.WindowShortcut
        sequence: "Ctrl+H"
        onActivated: {
            app.showHidden = !app.showHidden;
            app.loadFolder(app.currentPath);
        }
    }

    Shortcut {
        context: Qt.WindowShortcut
        sequences: [ "F5", "Ctrl+R" ]
        onActivated: app.refreshPanes()
    }

    Shortcut {
        context: Qt.WindowShortcut
        enabled: app.shortcutsEnabled
        sequence: "F2"
        onActivated: {
            var target = (app.isSplit && app.activePane === "right") ? (app.rightSelectedItem || app.selectedItem) : app.selectedItem;
            app.requestRename(target);
        }
    }

    Shortcut {
        context: Qt.WindowShortcut
        enabled: app.shortcutsEnabled
        sequence: "Delete"
        onActivated: app.requestDelete(null, false)
    }

    Shortcut {
        context: Qt.WindowShortcut
        enabled: app.shortcutsEnabled
        sequence: "Shift+Delete"
        onActivated: app.requestDelete(null, true)
    }

    Shortcut {
        context: Qt.WindowShortcut
        enabled: app.shortcutsEnabled
        sequences: [ "Ctrl+L", "Alt+D" ]
        onActivated: {
            if (app.viewMode === "kde") return;
            if (app.isSplit) (app.activePane === "right" ? paneBToolbar : paneAToolbar).startEdit();
            else toolbar.startEdit();
        }
    }

    Shortcut {
        context: Qt.WindowShortcut
        sequence: "Ctrl+,"
        onActivated: app.openAppearance()
    }

    Shortcut {
        context: Qt.WindowShortcut
        sequence: "Alt+Up"
        onActivated: app.navigateUp()
    }

    Component.onCompleted: {
        app.refreshMtp();
        app.forceActiveFocus();
        placesProc.running = true;
        app.refreshCloud();
        app.refreshSsh();
        loadFolder(app.currentPath);
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        // Barra de Título (Titlebar) com Placa e Busca dinâmicas
        Titlebar {
            id: titlebar
            Layout.fillWidth: true
            currentFolder: (app.isSplit && app.activePane === "right") ? app.rightFolderName : app.currentFolderName
            activePlate: app.pickerMode ? app.pickerPlate() : app.activePlateName
            brandEnabled: !app.pickerMode
            showSearch: !app.isSplit
            onSearchRequested: function(query) {
                app.searchFiles("left", query);
            }
            onSearchCleared: {
                app.searchFiles("left", "");
            }
            onBrandClicked: app.openDashboard()
        }

        // Banner de erro: faixa com marcador "// ERRO_" e hairline
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: app.errorMessage !== "" ? 34 : 0
            visible: app.errorMessage !== ""
            color: Qt.rgba(Tokens.sun.r, Tokens.sun.g, Tokens.sun.b, 0.10)

            Rectangle {
                anchors.bottom: parent.bottom
                width: parent.width
                height: 1
                color: Qt.rgba(Tokens.sun.r, Tokens.sun.g, Tokens.sun.b, 0.5)
            }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 20
                anchors.rightMargin: 20
                spacing: 10

                Text { textFormat: Text.PlainText; text: "//"; font.family: Tokens.mono; font.pixelSize: 11; color: KappaTheme.inkDim }
                Text {
                    textFormat: Text.PlainText
                    text: app.isPt ? "ERRO_" : "ERROR_"
                    font.family: Tokens.ui
                    font.pixelSize: 11
                    font.weight: Font.Medium
                    font.letterSpacing: 2.2
                    color: Tokens.sun
                }
                Text {
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    text: app.errorMessage
                    elide: Text.ElideRight
                    font.family: Tokens.ui
                    font.pixelSize: 12
                    color: KappaTheme.ink
                }
                Text {
                    textFormat: Text.PlainText
                    text: "×"
                    font.pixelSize: 18
                    color: KappaTheme.inkDim
                    MouseArea {
                        anchors.fill: parent
                        anchors.margins: -6
                        cursorShape: Qt.PointingHandCursor
                        onClicked: app.errorMessage = ""
                    }
                }
            }
        }

        // Área Principal (Sidebar + Conteúdo Central + Painel de Detalhes)
        RowLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 0

            // Sidebar / Rail lateral com espaçamento exato do Figcraft
            Sidebar {
                Layout.fillHeight: true
                // Na visão MTP nenhum lugar local fica marcado: só o celular aberto
                currentPath: app.viewMode === "mtp" ? "" : app.currentPath
                activeMtpId: app.viewMode === "mtp" ? app.mtpDevice : ""
                placesList: app.placesList
                cloudList: app.cloudList
                cloudBusy: app.cloudBusy
                onCloudClicked: function(remote) { app.cloudClicked(remote); }
                onCloudUnmountRequested: function(name) { app.cloudUnmount(name); }
                sshList: app.sshList
                sshAvailable: app.sshAvailable
                sshBusy: app.sshBusy
                onSshClicked: function(server) { app.sshClicked(server); }
                onSshUnmountRequested: function(name) { app.sshUnmount(name); }
                onSshForgetRequested: function(name) { app.sshForget(name); }
                onSshConnectRequested: app.openConnect("", "")
                pinnedList: app.pinnedPlaces
                trashActive: app.viewMode === "trash"
                onTrashClicked: app.openTrash()
                canPin: app.draggingFolders.length > 0
                onPinDropped: app.pinPlaces(app.draggingFolders)
                onDropRequested: function(paths, destDir) { app.requestDrop(paths, destDir); }
                onUnpinRequested: function(p) { app.unpinPlace(p); }
                devicesList: app.devicesList
                mtpList: app.mtpList
                onMtpClicked: function(dev) { app.mtpClicked(dev); }
                onNavigateRequested: function(p) {
                    if (app.isSplit && app.activePane === "right") {
                        app.loadRightFolder(p);
                    } else {
                        app.loadFolder(p);
                    }
                }
                onKdeDeviceClicked: function(dev) {
                    if (app.pickerMode) return;
                    app.activeKdeDevice = dev;
                    app.viewMode = "kde";
                }
                onDeviceMountRequested: function(dev) {
                    app.mountAndOpenDevice(dev);
                }
                onDeviceEjectRequested: function(blockOrPath) {
                    app.ejectDevice(blockOrPath);
                }
            }

            // Área Central (Abas + Toolbar + Filtros de Busca + Viewport de Arquivos)
            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 0

                // Barra de Abas: Só aparece quando houver mais de uma aba!
                TabBar {
                    id: tabNav
                    Layout.fillWidth: true
                    Layout.preferredHeight: app.tabs.length > 1 ? 38 : 0
                    visible: app.tabs.length > 1
                    tabs: app.tabs
                    activeIndex: app.activeTabIndex
                    onTabSelected: function(idx, p) {
                        app.activeTabIndex = idx;
                        app.loadFolder(p);
                        app.backStack = [];
                    }
                    onTabClosed: function(idx) {
                        app.closeTab(idx);
                    }
                    onNewTabRequested: {
                        app.openNewTab(app.currentPath);
                    }

                    Behavior on Layout.preferredHeight {
                        NumberAnimation { duration: 140; easing.type: Easing.OutExpo }
                    }
                }

                // Toolbar (Breadcrumbs + Ordenar + Agrupar + Modo + Dividir F3 + Detalhes)
                Toolbar {
                    id: toolbar
                    Layout.fillWidth: true
                    Layout.preferredHeight: (!app.isSplit && (!app.dedicatedView || app.viewMode === "mtp")) ? 52 : 0
                    visible: !app.isSplit && (!app.dedicatedView || app.viewMode === "mtp")
                    currentPath: app.currentPath
                    canGoBack: app.backStack.length > 0
                    onBackRequested: app.goBack(false)
                    customCrumbs: app.viewMode === "mtp" ? app.mtpToolbarCrumbs() : null
                    viewMode: app.viewMode === "mtp" ? (app.mtpGrid ? "grid" : "list") : (app.viewMode === "kde" ? "list" : app.viewMode)
                    isSplit: app.isSplit
                    showDetails: app.showDetails
                    sortField: app.sortField
                    sortDirection: app.sortDirection
                    groupByType: app.groupByType
                    onNavigateRequested: function(p) {
                        if (p === "mtp:up") app.mtpUp();
                        else if (p.indexOf("mtp:") === 0) app.mtpTo(parseInt(p.substring(4)));
                        else app.loadFolder(p);
                    }
                    onViewModeRequested: function(mode) {
                        if (app.viewMode === "mtp") app.mtpGrid = (mode === "grid");
                        else app.setViewMode("left", mode);
                    }
                    onSortMenuRequested: function(x, y) {
                        app.openSortMenu("left", x, y);
                    }
                    onToggleGroupRequested: app.toggleGroup("left")
                    onToggleSplitRequested: app.toggleSplit()
                    onToggleDetailsRequested: {
                        app.showDetails = !app.showDetails;
                    }
                }

                // Filtros de Busca com Chips (visível quando pesquisando)
                SearchFilterBar {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 40
                    visible: !app.isSplit && app.isSearching
                    activeCategory: app.activeCategoryFilter
                    searchScope: app.searchScope
                    counts: app.viewMode === "mtp" ? app.mtpCounts() : app.categoryCounts
                    onCategoryChanged: function(cat) {
                        app.setCategoryFilter("left", cat);
                    }
                    onScopeChanged: function(sc) {
                        app.setSearchScope("left", sc);
                    }
                }

                // Visualização Dedicada do Dispositivo KDE Connect (Frame 425)
                KdeDeviceView {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    visible: app.viewMode === "kde"
                    device: app.activeKdeDevice
                    onActionRequested: function(action, devId) {
                        if (action === "ping") {
                            actionProc.command = [app.backendBin, "--kde-ping", devId];
                        } else if (action === "ring") {
                            actionProc.command = [app.backendBin, "--kde-ring", devId];
                        } else if (action === "clipboard") {
                            actionProc.command = [app.backendBin, "--kde-clipboard", devId];
                        } else if (action === "mount") {
                            actionProc.command = [app.backendBin, "--kde-mount", devId];
                        }
                        actionProc.running = true;
                    }
                    onFolderOpened: function(fPath) {
                        app.viewMode = "list";
                        app.loadFolder(fPath);
                    }
                }

                // Painel inicial: estado do sistema (discos, recentes, downloads...)
                Dashboard {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    visible: app.viewMode === "dash"
                    devicesList: app.devicesList
                    sshList: app.sshList
                    cloudList: app.cloudList
                    mtpList: app.mtpList
                    pinnedPlaces: app.pinnedPlaces
                    onDeviceClicked: function(dev) { app.mountAndOpenDevice(dev); }
                    onNavigateRequested: function(p) {
                        if (app.isSplit && app.activePane === "right") app.loadRightFolder(p);
                        else app.loadFolder(p);
                    }
                    onOpenRequested: function(item) { app.openItem(item); }
                    onConnectedClicked: function(kind, ref) {
                        if (kind === "kde") {
                            app.activeKdeDevice = ref;
                            app.viewMode = "kde";
                        } else if (kind === "mtp") {
                            app.mtpClicked(ref);
                        } else if (kind === "ssh") {
                            app.sshClicked(ref);
                        } else if (kind === "cloud") {
                            app.cloudClicked(ref);
                        }
                    }
                }

                // Lixeira navegável: restaurar/purgar/esvaziar pelo backend
                TrashView {
                    id: trashView
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    visible: app.viewMode === "trash"
                    onRestoreRequested: function(ids) { app.trashRestore(ids); }
                    onPurgeRequested: function(ids) { app.trashPurge(ids); }
                    onEmptyRequested: app.trashEmpty()
                    onExitRequested: app.loadFolder(app.currentPath)
                }

                // Navegação de celular MTP (somente leitura)
                MtpBrowser {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    visible: !app.isSplit && app.viewMode === "mtp"
                    items: app.mtpBrowseItems
                    status: app.mtpStatus
                    gridMode: app.mtpGrid
                    sortField: app.sortField
                    sortDirection: app.sortDirection
                    nameMatcher: app.makeNameMatcher(app.activeSearchQuery)
                    category: app.activeCategoryFilter
                    categoryOf: app.mtpCategory
                    selectedNames: app.mtpSelected
                    deviceTitle: app.mtpDeviceName
                    deviceMeta: app.mtpMetaText()
                    connected: app.mtpConnected
                    onRefreshRequested: app.loadMtpLevel()
                    onQuickOpenRequested: function(storage, names) { app.activePane = "left"; app.mtpQuickOpen(storage, names); }
                    canPaste: app.mtpClip !== null || app.clipboardPaths.length > 0
                    canSendToPane: app.isSplit
                    onSelectionRequested: function(names) { app.activePane = "left"; app.mtpSelected = names; if (names.length === 1) app.mtpAnchor = names[0]; }
                    onCopyRequested: app.mtpCopy(false)
                    onCutRequested: app.mtpCopy(true)
                    onPasteRequested: app.mtpPaste()
                    onSendToPaneRequested: function(mode) { app.mtpToOtherPane(mode); }
                    onDeleteRequested: app.requestMtpDelete()
                    onRenameRequested: app.startMtpRename()
                    onNewFolderRequested: app.mtpNewFolder()
                    onOpenSelectedRequested: app.mtpOpenSelected()
                    onRowsReported: function(names) { app.mtpRowNames = names; }
                    onSortHeaderClicked: function(field) { app.sortByHeader("left", field); }
                    systemRadius: app.systemRadius
                    isPt: app.isPt
                    onOpenItem: function(item) { app.mtpOpenItem(item); }
                }

                // Viewport de Arquivos em Modo Normal (Aba única)
                FileList {
                    id: fileList
                    loading: listProc.running
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    folderPath: app.currentPath
                    onDropRequested: function(paths, destDir) { app.requestDrop(paths, destDir); }
                    visible: !app.isSplit && !app.dedicatedView
                    entries: app.currentEntries
                    selectedItem: app.selectedItem
                    selectedPaths: app.selectedPaths
                    viewMode: app.viewMode
                    sortField: app.sortField
                    sortDirection: app.sortDirection
                    groupByType: app.groupByType
                    onSortHeaderClicked: function(field) {
                        app.sortByHeader("left", field);
                    }
                    onItemClicked: function(item, modifiers) {
                        app.clickItem("left", item, modifiers);
                    }
                    onBackgroundClicked: app.clearSelection("left")
                    onItemActivated: function(item) {
                        app.openItem(item);
                    }
                    onContextMenuRequested: function(item, x, y) {
                        if (!app.pickerMode) contextMenu.show(item, x, y, app.devicesList);
                    }
                }

                // Viewport de Split View em 2 Abas/Painéis com Toolbar dedicada e Redimensionamento (Frame 2414 / 2574)
                Item {
                    id: splitContainer
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    visible: app.isSplit && (!app.dedicatedView || app.viewMode === "mtp")

                    Timer {
                        id: splitCloseTimer
                        interval: Motion.split
                        repeat: false
                        onTriggered: { app.isSplit = false; app.splitClosing = false; }
                    }

                    // Painel A (Nó 2575: Pane A)
                    Item {
                        id: paneA
                        anchors.left: parent.left
                        anchors.top: parent.top
                        anchors.bottom: parent.bottom
                        width: Math.max(160, Math.min(parent.width - 169, (parent.width - 9) * app.splitRatio))

                        ColumnLayout {
                            anchors.fill: parent
                            spacing: 0

                            // Toolbar do Painel A (Nó 2499: 585x52)
                            Toolbar {
                                id: paneAToolbar
                                Layout.fillWidth: true
                                height: 52
                                isCompact: true
                                isActivePane: app.activePane === "left"
                                currentPath: app.currentPath
                                canGoBack: app.backStack.length > 0
                                onBackRequested: { app.activePane = "left"; app.goBack(false); }
                                customCrumbs: app.viewMode === "mtp" ? app.mtpToolbarCrumbs() : null
                                viewMode: app.viewMode === "mtp" ? (app.mtpGrid ? "grid" : "list") : (app.viewMode === "kde" ? "list" : app.viewMode)
                                onNavigateRequested: function(p) {
                                    app.activePane = "left";
                                    if (p === "mtp:up") app.mtpUp();
                        else if (p.indexOf("mtp:") === 0) app.mtpTo(parseInt(p.substring(4)));
                                    else app.loadFolder(p);
                                }
                                onViewModeRequested: function(mode) {
                                    app.activePane = "left";
                                    if (app.viewMode === "mtp") app.mtpGrid = (mode === "grid");
                                    else app.setViewMode("left", mode);
                                }
                            }

                            // Busca e ordenação do Painel A
                            PaneSearchBar {
                                id: paneASearch
                                Layout.fillWidth: true
                                Layout.preferredHeight: 40
                                folderName: app.viewMode === "mtp" ? (app.mtpStack.length > 0 ? app.mtpStack[app.mtpStack.length - 1].name : app.mtpDeviceName) : app.currentFolderName
                                sortField: app.sortField
                                sortDirection: app.sortDirection
                                onSearchRequested: function(query) {
                                    app.searchFiles("left", query);
                                }
                                onSearchCleared: app.searchFiles("left", "")
                                onSearchFocused: app.activePane = "left"
                                onLeaveRequested: app.forceActiveFocus()
                                onMoveRequested: function(delta) {
                                    app.activePane = "left";
                                    app.forceActiveFocus();
                                    app.selectNextItem(delta);
                                }
                                onActivateRequested: {
                                    var sel = app.selectedItem;
                                    if (sel) app.openItem(sel);
                                }
                                onSortMenuRequested: function(x, y) {
                                    app.activePane = "left";
                                    app.openSortMenu("left", x, y);
                                }
                            }

                            SearchFilterBar {
                                Layout.fillWidth: true
                                Layout.preferredHeight: 40
                                visible: app.isSearching
                                activeCategory: app.activeCategoryFilter
                                searchScope: app.searchScope
                                counts: app.viewMode === "mtp" ? app.mtpCounts() : app.categoryCounts
                                onCategoryChanged: function(cat) {
                                    app.activePane = "left";
                                    app.setCategoryFilter("left", cat);
                                }
                                onScopeChanged: function(sc) {
                                    app.activePane = "left";
                                    app.setSearchScope("left", sc);
                                }
                            }

                            // Celular MTP no Painel A (o Painel B continua local)
                            MtpBrowser {
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                visible: app.viewMode === "mtp"
                                items: app.mtpBrowseItems
                                status: app.mtpStatus
                                gridMode: app.mtpGrid
                                sortField: app.sortField
                                sortDirection: app.sortDirection
                                nameMatcher: app.makeNameMatcher(app.activeSearchQuery)
                                category: app.activeCategoryFilter
                                categoryOf: app.mtpCategory
                                selectedNames: app.mtpSelected
                                deviceTitle: app.mtpDeviceName
                                deviceMeta: app.mtpMetaText()
                                connected: app.mtpConnected
                                onRefreshRequested: app.loadMtpLevel()
                                onQuickOpenRequested: function(storage, names) { app.activePane = "left"; app.mtpQuickOpen(storage, names); }
                                canPaste: app.mtpClip !== null || app.clipboardPaths.length > 0
                                canSendToPane: app.isSplit
                                onSelectionRequested: function(names) { app.activePane = "left"; app.mtpSelected = names; if (names.length === 1) app.mtpAnchor = names[0]; }
                                onCopyRequested: app.mtpCopy(false)
                                onCutRequested: app.mtpCopy(true)
                                onPasteRequested: app.mtpPaste()
                                onSendToPaneRequested: function(mode) { app.mtpToOtherPane(mode); }
                                onDeleteRequested: app.requestMtpDelete()
                                onRenameRequested: app.startMtpRename()
                                onNewFolderRequested: app.mtpNewFolder()
                                onOpenSelectedRequested: app.mtpOpenSelected()
                                onRowsReported: function(names) { app.mtpRowNames = names; }
                                systemRadius: app.systemRadius
                                isPt: app.isPt
                                onOpenItem: function(item) { app.activePane = "left"; app.mtpOpenItem(item); }
                                onSortHeaderClicked: function(field) { app.activePane = "left"; app.sortByHeader("left", field); }
                            }

                            // Lista de arquivos do Painel A (Nó 2509)
                            FileList {
                                id: splitFileListA
                                loading: listProc.running
                                visible: app.viewMode !== "mtp"
                                showWatermark: false
                                folderPath: app.currentPath
                                onDropRequested: function(paths, destDir) { app.requestDrop(paths, destDir); }
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                entries: app.currentEntries
                                selectedItem: app.selectedItem
                                selectedPaths: app.selectedPaths
                                viewMode: app.viewMode
                                sortField: app.sortField
                                sortDirection: app.sortDirection
                                groupByType: app.groupByType
                                onSortHeaderClicked: function(field) {
                                    app.sortByHeader("left", field);
                                }
                                onItemClicked: function(item, modifiers) {
                                    app.clickItem("left", item, modifiers);
                                }
                                onBackgroundClicked: {
                                    app.activePane = "left";
                                    app.clearSelection("left");
                                }
                                onItemActivated: function(item) {
                                    app.activePane = "left";
                                    app.openItem(item);
                                }
                                onContextMenuRequested: function(item, x, y) {
                                    app.activePane = "left";
                                    if (!app.pickerMode) contextMenu.show(item, x, y, app.devicesList);
                                }
                            }
                        }

                        MouseArea {
                            anchors.fill: parent
                            propagateComposedEvents: true
                            onPressed: function(mouse) {
                                app.blurPaneSearch();
                                app.activePane = "left";
                                mouse.accepted = false;
                            }
                        }
                    }

                    // Divisor e Alça de Redimensionamento (Nós 2646 e 2647)
                    Item {
                        id: splitterItem
                        anchors.left: paneA.right
                        anchors.top: parent.top
                        anchors.bottom: parent.bottom
                        width: 9
                        z: 10

                        // Linha vertical de 1px (Nó 2646: Divisor)
                        Rectangle {
                            anchors.centerIn: parent
                            width: 1
                            height: parent.height
                            color: Qt.rgba(KappaTheme.sun.r, KappaTheme.sun.g, KappaTheme.sun.b, 0.35)
                        }

                        // Alça Divisora (Nó 2647: Alca divisor - 9x40)
                        Rectangle {
                            anchors.centerIn: parent
                            width: 9
                            height: 40
                            radius: app.systemRadius
                            color: KappaTheme.paperLift
                            border.width: 1
                            border.color: KappaTheme.sun

                            Column {
                                anchors.centerIn: parent
                                spacing: 3

                                Repeater {
                                    model: 3
                                    delegate: Rectangle {
                                        width: 3
                                        height: 3
                                        color: KappaTheme.sun
                                    }
                                }
                            }
                        }

                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.SplitHCursor
                            hoverEnabled: true
                            onPositionChanged: function(mouse) {
                                if (pressed) {
                                    var mapped = mapToItem(splitContainer, mouse.x, mouse.y);
                                    var ratio = mapped.x / splitContainer.width;
                                    app.splitRatio = Math.max(0.15, Math.min(0.85, ratio));
                                }
                            }
                        }
                    }

                    // Painel B (Nó 2576: Pane B)
                    Item {
                        id: paneB
                        anchors.left: splitterItem.right
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.bottom: parent.bottom
                        enabled: !app.splitClosing
                        opacity: (app.isSplit && !app.splitClosing) ? 1 : 0
                        transform: Translate {
                            x: (app.isSplit && !app.splitClosing) ? 0 : 24
                            Behavior on x { NumberAnimation { duration: Motion.split; easing.type: Motion.easeEmph } }
                        }
                        Behavior on opacity { NumberAnimation { duration: Motion.split; easing.type: Motion.easeEmph } }

                        ColumnLayout {
                            anchors.fill: parent
                            spacing: 0

                            // Toolbar do Painel B (Nó 2577: 585x52)
                            Toolbar {
                                id: paneBToolbar
                                Layout.fillWidth: true
                                height: 52
                                isCompact: true
                                isActivePane: app.activePane === "right"
                                currentPath: app.rightPath
                                canGoBack: app.rightBackStack.length > 0
                                onBackRequested: { app.activePane = "right"; app.goBack(true); }
                                showCloseSplit: true
                                onCloseSplitRequested: {
                                    app.toggleSplit();
                                }
                                viewMode: app.rightViewMode
                                onNavigateRequested: function(p) {
                                    app.activePane = "right";
                                    app.loadRightFolder(p);
                                }
                                onViewModeRequested: function(mode) {
                                    app.activePane = "right";
                                    app.setViewMode("right", mode);
                                }
                            }

                            // Busca e ordenação do Painel B
                            PaneSearchBar {
                                id: paneBSearch
                                Layout.fillWidth: true
                                Layout.preferredHeight: 40
                                folderName: app.rightFolderName
                                sortField: app.rightSortField
                                sortDirection: app.rightSortDirection
                                onSearchRequested: function(query) {
                                    app.searchFiles("right", query);
                                }
                                onSearchCleared: app.searchFiles("right", "")
                                onSearchFocused: app.activePane = "right"
                                onLeaveRequested: app.forceActiveFocus()
                                onMoveRequested: function(delta) {
                                    app.activePane = "right";
                                    app.forceActiveFocus();
                                    app.selectNextItem(delta);
                                }
                                onActivateRequested: {
                                    var sel = app.rightSelectedItem;
                                    if (sel) app.openItem(sel);
                                }
                                onSortMenuRequested: function(x, y) {
                                    app.activePane = "right";
                                    app.openSortMenu("right", x, y);
                                }
                            }

                            SearchFilterBar {
                                Layout.fillWidth: true
                                Layout.preferredHeight: 40
                                visible: app.rightIsSearching
                                activeCategory: app.rightCategoryFilter
                                searchScope: app.rightSearchScope
                                counts: app.rightCategoryCounts
                                onCategoryChanged: function(cat) {
                                    app.activePane = "right";
                                    app.setCategoryFilter("right", cat);
                                }
                                onScopeChanged: function(sc) {
                                    app.activePane = "right";
                                    app.setSearchScope("right", sc);
                                }
                            }

                            // Lista de arquivos do Painel B (Nó 2587)
                            FileList {
                                id: splitFileListB
                                loading: rightListProc.running
                                folderPath: app.rightPath
                                onDropRequested: function(paths, destDir) { app.requestDrop(paths, destDir); }
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                entries: app.rightEntries
                                selectedItem: app.rightSelectedItem
                                selectedPaths: app.rightSelectedPaths
                                viewMode: app.rightViewMode
                                sortField: app.rightSortField
                                sortDirection: app.rightSortDirection
                                groupByType: app.rightGroupByType
                                onSortHeaderClicked: function(field) {
                                    app.sortByHeader("right", field);
                                }
                                onItemClicked: function(item, modifiers) {
                                    app.clickItem("right", item, modifiers);
                                }
                                onBackgroundClicked: {
                                    app.activePane = "right";
                                    app.clearSelection("right");
                                }
                                onItemActivated: function(item) {
                                    app.activePane = "right";
                                    if (item.is_dir) {
                                        app.loadRightFolder(item.path);
                                    } else {
                                        app.openItem(item);
                                    }
                                }
                                onContextMenuRequested: function(item, x, y) {
                                    app.activePane = "right";
                                    if (!app.pickerMode) contextMenu.show(item, x, y, app.devicesList);
                                }
                            }
                        }

                        MouseArea {
                            anchors.fill: parent
                            propagateComposedEvents: true
                            onPressed: function(mouse) {
                                app.blurPaneSearch();
                                app.activePane = "right";
                                mouse.accepted = false;
                            }
                        }
                    }
                }
            }

            // Painel de Detalhes com Animação de Slide Suave (Frame 155 - 340px)
            DetailsPanel {
                id: detailsDrawer
                Layout.fillHeight: true
                Layout.preferredWidth: app.showDetails ? 340 : 0
                visible: Layout.preferredWidth > 0
                fileItem: app.activeSelectedItem || (app.currentEntries.length > 0 ? app.currentEntries[0] : null)
                isOpen: app.showDetails
                onCloseRequested: {
                    app.showDetails = false;
                }
                onOpenRequested: function(item) {
                    app.openItem(item);
                }
                onCopyRequested: function(text, message) {
                    app.copyText(text, message);
                }
                onCreateShortcutRequested: function(path) {
                    app.createShortcut(path);
                }
                onSetWallpaperRequested: function(wallPath) {
                    actionProc.command = ["swww", "img", wallPath];
                    actionProc.running = true;
                }

                Behavior on Layout.preferredWidth {
                    NumberAnimation {
                        duration: Motion.split
                        easing.type: Motion.easeEmph
                    }
                }
            }
        }

        // Barra do seletor (portal FileChooser): só aparece com KAPPA_PICKER
        PickerBar {
            id: pickerBar
            Layout.fillWidth: true
            Layout.preferredHeight: 56
            visible: app.pickerMode
            z: 5
            mode: app.pickerKind
            acceptLabel: app.pickerAcceptText
            currentName: app.pickerCurrentName
            filters: app.pickerFilters
            filterIndex: app.pickerFilterIndex
            canAccept: app.pickerCanAccept()
            hint: app.pickerHint()
            onAccepted: function(name) { app.pickerAccept(name); }
            onCancelRequested: app.pickerCancel()
            onFilterChosen: function(index) { app.pickerSetFilter(index); }
        }

        // Barra de Status (Statusbar com "Tema: segue o wallpaper")
        Statusbar {
            Layout.fillWidth: true
            totalItems: app.viewMode === "trash" ? trashView.itemCount : app.viewMode === "kde" ? 1 : app.activeEntries().length
            selectedItem: app.activeSelectedItem
            selectedCount: app.activeSelectedCount
            transferState: app.transferState
            transferFraction: app.transferFraction
            transferMode: app.transferMode
            onThemeClicked: app.openAppearance()
        }
    }

    // Menu Ordenar Flutuante (Frame 2866 do Figcraft - 252x256)
    SortMenu {
        id: sortMenu
        z: 101
        anchors.fill: parent
        sortField: app.sortMenuPane === "right" ? app.rightSortField : app.sortField
        sortDirection: app.sortMenuPane === "right" ? app.rightSortDirection : app.sortDirection
        groupByType: app.sortMenuPane === "right" ? app.rightGroupByType : app.groupByType
        onSortFieldSelected: function(field) {
            app.setSortField(app.sortMenuPane, field);
        }
        onSortDirectionSelected: function(dir) {
            app.setSortDirection(app.sortMenuPane, dir);
        }
        onToggleGroupByType: app.toggleGroup(app.sortMenuPane)
    }

    // Menu de Contexto Flutuante Pixel-Perfect
    ContextMenu {
        id: contextMenu
        z: 100
        anchors.fill: parent
        undoLabel: app.undoTop ? app.undoText(app.undoTop) : ""
        batchRenameAvailable: app.batchRenameAvailable
        onUndoTriggered: app.undoLast()
        onQuickPreviewTriggered: function(item) {
            if (item) app.openQuickPreview(item);
        }
        onBatchRenameTriggered: function() {
            app.tryBatchRename(null);
        }
        onOpenTriggered: function(item) {
            if (item) app.openItem(item);
        }
        onOpenWithListRequested: function(item) {
            app.listOpenWith(item);
        }
        onOpenWithTriggered: function(item, appId, remember) {
            app.openItemWith(item, appId, remember);
        }
        onOpenWithForgetTriggered: function(item) {
            app.forgetOpenDefault(item);
        }
        onOpenWithOtherTriggered: function(item) {
            app.openWithOther(item);
        }
        onOpenNewTabTriggered: function(item) {
            var targetPath = (item && item.is_dir) ? item.path : ((app.isSplit && app.activePane === "right") ? app.rightPath : app.currentPath);
            app.openNewTab(targetPath);
        }
        onOpenTerminalTriggered: function(item) {
            var target = (item && item.path) ? item.path : ((app.isSplit && app.activePane === "right") ? app.rightPath : app.currentPath);
            app.openTerminalAt(target);
        }
        onPlayRyotunesTriggered: function(item) {
            if (item) app.openItem(item);
        }
        onCopyTriggered: function(item) {
            app.copyItem(item);
        }
        onCutTriggered: function(item) {
            app.cutItem(item);
        }
        onPasteTriggered: function() {
            app.pasteItem();
        }
        onNewFolderTriggered: function() {
            app.createNewFolder();
        }
        onReloadTriggered: function() {
            if (app.isSplit && app.activePane === "right") {
                app.loadRightFolder(app.rightPath);
            } else {
                app.loadFolder(app.currentPath);
            }
        }
        onSelectAllTriggered: function() {
            app.selectAll();
        }
        onCopyPathTriggered: function(item) {
            app.copyPath(item);
        }
        onTrashTriggered: function(item) {
            app.requestDelete(item, false);
        }
        onRenameTriggered: function(item) {
            app.requestRename(item);
        }
        onCompressTriggered: function(item, format) {
            app.compressItems(item, format);
        }
        onExtractTriggered: function(item) {
            app.extractItem(item);
        }
        onSendKdeTriggered: function(item, devId) {
            if (item && item.path && !app.pickerMode) {
                actionProc.command = [app.backendBin, "--kde-share", devId, item.path];
                actionProc.running = true;
            }
        }
        onPropertiesTriggered: function(item) {
            if (item) {
                app.clickItem((app.isSplit && app.activePane === "right") ? "right" : "left", item, 0);
            }
            app.showDetails = true;
        }
    }

    // Cartão de progresso de cópia/movimentação
    TransferCard {
        id: transferCard
        z: 90
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.rightMargin: 16
        anchors.bottomMargin: 36 + 16
        state: app.transferState
        mode: app.transferMode
        name: app.transferName
        destDir: app.transferDestDir
        index: app.transferIndex
        items: app.transferItems
        done: app.transferDone
        total: app.transferTotal
        speed: app.transferSpeed
        seconds: app.transferSeconds
        skipped: app.transferSkipped
        errorText: app.errorMessage
        onCancelRequested: app.cancelTransfer()
        onPauseToggled: app.togglePauseTransfer()
        onDismissed: app.transferState = "idle"
        onRevealRequested: {
            app.transferState = "idle";
            app.refreshPanes();
        }
    }

    // Diálogo de Aparência (Frames "Kappa / Aparência")
    AppearanceDialog {
        id: appearanceDialog
        z: 130
        anchors.fill: parent
        onClosed: {
            app.showAppearance = false;
            app.forceActiveFocus();
        }
    }

    // Confirmação para abrir arquivos que podem executar código
    ConfirmModal {
        id: confirmModal
        z: 125
        anchors.fill: parent
        onConfirmed: app.pickerOverwritePath !== "" ? app.pickerConfirmOverwrite() : app.confirmOpen()
        onCancelled: app.cancelOpen()
    }

    // Modal de confirmação de exclusão (Frames "Confirmar exclusão")
    DeleteModal {
        id: deleteModal
        z: 120
        anchors.fill: parent
        onConfirmed: app.confirmDelete()
        onCancelled: app.cancelDelete()
    }

    // Modal "Conectar a servidor" (SSH)
    ConnectModal {
        id: connectModal
        z: 112
        anchors.fill: parent
        active: app.showConnectModal
        onSubmitted: function(target, password) {
            app.showConnectModal = false;
            app.forceActiveFocus();
            app.sshConnect(target, password);
        }
        onCancelled: {
            app.showConnectModal = false;
            app.forceActiveFocus();
        }
    }

    // Modal de renomeação (F2 / nova pasta)
    RenameModal {
        id: renameModal
        z: 110
        anchors.fill: parent
        active: app.showRenameModal
        onSubmitted: function(newName) { app.submitRename(newName); }
        onCancelled: {
            app.showRenameModal = false;
            app.renameTargetItem = null;
            app.forceActiveFocus();
        }
    }

    // Prévia rápida (Espaço / menu): o próprio modal trata as teclas
    QuickPreview {
        id: quickPreview
        z: 118
        anchors.fill: parent
        backendBin: app.backendBin
        onClosed: app.showQuickPreview = false
        onNext: app.previewStep(1)
        onPrevious: app.previewStep(-1)
        onOpenRequested: function(it) {
            app.closeQuickPreview();
            if (it) app.openItem(it);
        }
    }

    // Renomear em lote (F2 / menu com 2+ selecionados)
    BatchRenameModal {
        id: batchRenameModal
        z: 111
        anchors.fill: parent
        backendBin: app.backendBin
        paths: app.batchRenamePaths
        onApplied: function(renamed) { app.onBatchRenameApplied(renamed); }
        onCanceled: app.cancelBatchRename()
    }

    // Modal "Copiar ou mover?" ao soltar arquivos numa pasta
    DropModal {
        id: dropModal
        z: 115
        anchors.fill: parent
        active: app.showDropModal
        paths: app.dropPaths
        destDir: app.dropDest
        onChosen: function(mode) { app.confirmDrop(mode); }
        onCancelled: app.closeDropModal()
    }

    // Modal de conflito de nome ao colar/mover (Pular, Manter os dois, Substituir)
    ConflictModal {
        id: conflictModal
        z: 116
        anchors.fill: parent
        onResolved: function(policy) {
            var pending = app.pendingTransfer;
            app.pendingTransfer = null;
            app.showConflictModal = false;
            app.forceActiveFocus();
            if (pending) app.runTransfer(pending.mode, pending.sources, pending.destDir, policy);
        }
        onCanceled: {
            app.pendingTransfer = null;
            app.showConflictModal = false;
            app.forceActiveFocus();
        }
    }

    // Modal "Abrir com > Outro aplicativo…"
    OpenWithModal {
        id: openWithModal
        z: 110
        anchors.fill: parent
        active: app.showOpenWithModal
        onChosen: function(appId, remember) {
            app.openItemWith(app.openWithTarget, appId, remember);
            app.closeOpenWithModal();
        }
        onCancelled: app.closeOpenWithModal()
    }

    // Aviso de arrasto em andamento (os arquivos saem como lista de URIs para a janela de destino)
    Rectangle {
        id: dragPill
        z: 125
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: app.draggingCount > 0 ? 48 : 32
        implicitWidth: dragPillRow.implicitWidth + 32
        implicitHeight: 34
        radius: app.systemRadius
        color: KappaTheme.paperLift
        border.width: 1
        border.color: KappaTheme.sun
        opacity: app.draggingCount > 0 ? 1 : 0
        visible: opacity > 0
        scale: app.draggingCount > 0 ? 1 : 0.96
        Behavior on opacity { NumberAnimation { duration: Motion.menu; easing.type: Motion.easeOut } }
        Behavior on scale { NumberAnimation { duration: Motion.menu; easing.type: Motion.easeOut } }
        Behavior on anchors.bottomMargin { NumberAnimation { duration: Motion.menu; easing.type: Motion.easeOut } }

        Row {
            id: dragPillRow
            anchors.centerIn: parent
            spacing: 10

            Text {
                id: dragArrow
                textFormat: Text.PlainText
                text: "↗"
                font.family: Tokens.mono
                font.pixelSize: 14
                color: KappaTheme.sun
                SequentialAnimation on y {
                    running: app.draggingCount > 0
                    loops: Animation.Infinite
                    NumberAnimation { from: 0; to: -3; duration: 380; easing.type: Easing.InOutSine }
                    NumberAnimation { from: -3; to: 0; duration: 380; easing.type: Easing.InOutSine }
                }
            }
            Text {
                textFormat: Text.PlainText
                text: (app.isPt ? "ARRASTANDO_ " : "DRAGGING_ ") + app.draggingCount + (app.isPt ? (app.draggingCount === 1 ? " item" : " itens") : (app.draggingCount === 1 ? " item" : " items"))
                font.family: Tokens.mono
                font.pixelSize: 11
                font.letterSpacing: 1.4
                color: KappaTheme.ink
            }
        }
    }

    // Toast rápido (aviso de cópia)
    Rectangle {
        id: toast
        z: 130
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: app.statusNotice !== "" ? 56 : 40
        implicitWidth: toastText.implicitWidth + 32
        implicitHeight: 36
        radius: app.systemRadius
        color: KappaTheme.paperLift
        border.width: 1
        border.color: KappaTheme.sun
        opacity: app.statusNotice !== "" ? 1 : 0
        visible: opacity > 0
        Behavior on opacity { NumberAnimation { duration: 150 } }
        Behavior on anchors.bottomMargin { NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }
        Text {
            id: toastText
            anchors.centerIn: parent
            textFormat: Text.PlainText
            text: app.statusNotice
            font.family: Tokens.ui
            font.pixelSize: 12
            color: KappaTheme.ink
        }
    }
}
