import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import QtQuick.Shapes
import Quickshell.Io
import "Kappa/Ui/Singletons"

Item {
    id: root

    property var entries: []
    property string viewMode: "list"
    property var selectedItem: null
    property var selectedPaths: []
    readonly property var selectedSet: {
        var m = ({});
        for (var i = 0; i < selectedPaths.length; i++) m[selectedPaths[i]] = true;
        return m;
    }
    readonly property int selectedIndex: {
        if (!selectedItem || !entries || entries.length === 0) return -1;
        for (var i = 0; i < entries.length; i++) {
            if (entries[i].path === selectedItem.path) return i;
        }
        return -1;
    }
    property string sortField: "name"
    property string sortDirection: "asc"
    property bool groupByType: false
    property bool showWatermark: true
    // Em painéis estreitos (split view) a coluna TIPO some para o nome não ser cortado
    readonly property bool showTypeColumn: root.width >= 760
    readonly property bool isPt: I18n.lang.startsWith("pt")
    readonly property int effectiveRadius: (typeof app !== "undefined" && app && app.systemRadius !== undefined) ? app.systemRadius : Tokens.radius
    property string backendBin: (typeof app !== "undefined" && app && app.backendBin) ? app.backendBin : ""

    // Fila global de miniaturas (vídeo/PDF) só no modo grade: até 2 processos simultâneos
    property var thumbCache: ({})
    property int thumbCacheRev: 0
    property var thumbQueue: []
    property var thumbActive: ({})

    function isThumbTarget(item) {
        if (!item || item.is_dir || item.is_symlink === true || item.is_regular !== true) return false;
        if (item.kind === "video") return true;
        return KappaSafe.extOf(item.name || "") === "pdf";
    }

    function thumbKey(item) {
        if (!item) return "";
        return (item.path || "") + "|" + (item.modified_timestamp || 0);
    }

    function thumbUrlFor(item) {
        var _rev = root.thumbCacheRev;
        if (!item) return "";
        var key = thumbKey(item);
        return (root.thumbCache[key] !== undefined) ? root.thumbCache[key] : "";
    }

    function enqueueThumb(item) {
        if (root.viewMode !== "grid" || !root.backendBin || !isThumbTarget(item)) return;
        var key = thumbKey(item);
        if (!key || root.thumbCache[key] !== undefined || root.thumbActive[key] === true) return;
        for (var i = 0; i < root.thumbQueue.length; i++) {
            if (root.thumbQueue[i].key === key) return;
        }
        root.thumbQueue.push({ key: key, path: item.path });
        pumpThumbQueue();
    }

    function dequeueThumb(key) {
        if (!key || root.thumbQueue.length === 0) return;
        for (var i = root.thumbQueue.length - 1; i >= 0; i--) {
            if (root.thumbQueue[i].key === key) {
                root.thumbQueue.splice(i, 1);
            }
        }
    }

    function clearThumbQueue() {
        root.thumbQueue = [];
    }

    function pumpThumbQueue() {
        if (root.viewMode !== "grid" || !root.backendBin || root.thumbQueue.length === 0) return;
        if (!thumbWorker0.running) {
            var next0 = root.thumbQueue.shift();
            if (next0) {
                root.thumbActive[next0.key] = true;
                thumbWorker0.targetKey = next0.key;
                thumbWorker0.command = [root.backendBin, "--thumb", next0.path];
                thumbWorker0.running = true;
            }
        }
        if (root.thumbQueue.length > 0 && !thumbWorker1.running) {
            var next1 = root.thumbQueue.shift();
            if (next1) {
                root.thumbActive[next1.key] = true;
                thumbWorker1.targetKey = next1.key;
                thumbWorker1.command = [root.backendBin, "--thumb", next1.path];
                thumbWorker1.running = true;
            }
        }
    }

    function finishThumb(key, rawOut) {
        delete root.thumbActive[key];
        var url = "";
        var txt = (rawOut || "").trim();
        if (txt !== "") {
            try {
                var res = JSON.parse(txt);
                if (res && res.ok === true && res.image) {
                    url = KappaSafe.fileUrl(res.image);
                }
            } catch (e) {
                url = "";
            }
        }
        root.thumbCache[key] = url;
        root.thumbCacheRev++;
        pumpThumbQueue();
    }

    onViewModeChanged: {
        if (viewMode !== "grid") clearThumbQueue();
    }

    Process {
        id: thumbWorker0
        property string targetKey: ""
        stdout: StdioCollector {
            id: thumbOut0
            waitForEnd: true
        }
        onExited: function() {
            var k = thumbWorker0.targetKey;
            thumbWorker0.targetKey = "";
            root.finishThumb(k, thumbOut0.text);
        }
    }

    Process {
        id: thumbWorker1
        property string targetKey: ""
        stdout: StdioCollector {
            id: thumbOut1
            waitForEnd: true
        }
        onExited: function() {
            var k = thumbWorker1.targetKey;
            thumbWorker1.targetKey = "";
            root.finishThumb(k, thumbOut1.text);
        }
    }

    function formatFileType(item) {
        if (!item) return "—";
        if (item.is_dir) return root.isPt ? "Pasta" : "Folder";
        var k = item.kind;
        var ext = "";
        if (item.name && item.name.lastIndexOf(".") !== -1) {
            ext = item.name.substring(item.name.lastIndexOf(".") + 1).toUpperCase();
        }
        if (k === "image") {
            return ext ? (ext + (root.isPt ? " (Imagem)" : " (Image)")) : (root.isPt ? "Imagem" : "Image");
        }
        if (k === "document") {
            if (ext === "PDF") return "PDF";
            if (ext === "MD") return "Markdown";
            if (ext === "TXT") return root.isPt ? "Texto" : "Text";
            return ext ? (ext + (root.isPt ? " (Doc)" : " (Doc)")) : (root.isPt ? "Documento" : "Document");
        }
        if (k === "code") {
            if (ext === "RS") return "Rust";
            if (ext === "QML") return "QML";
            if (ext === "JSON") return "JSON";
            if (ext === "TOML") return "TOML";
            if (ext === "TS" || ext === "JS") return ext;
            if (ext === "SH") return "Shell";
            return ext ? (ext + (root.isPt ? " (Código)" : " (Code)")) : (root.isPt ? "Código" : "Code");
        }
        if (k === "audio") {
            return ext ? (ext + (root.isPt ? " (Áudio)" : " (Audio)")) : (root.isPt ? "Áudio" : "Audio");
        }
        if (k === "video") {
            return ext ? (ext + (root.isPt ? " (Vídeo)" : " (Video)")) : (root.isPt ? "Vídeo" : "Video");
        }
        if (k === "archive") {
            return ext ? (ext + (root.isPt ? " (Arquivo)" : " (Archive)")) : (root.isPt ? "Compactado" : "Archive");
        }
        if (ext) return ext;
        return root.isPt ? "Arquivo" : "File";
    }
    // Arrastar para outra janela (terminal, chat, editor...): envia a localização dos itens.
    // O que sai é só o caminho dos itens que você arrastou; o Kappa NÃO aceita soltar nada aqui.
    function dragPaths(item) {
        if (selectedSet[item.path] !== true) return [item.path];
        var out = [];
        for (var i = 0; i < entries.length; i++) {
            if (selectedSet[entries[i].path] === true) out.push(entries[i].path);
        }
        return out.length > 0 ? out : [item.path];
    }

    // Pastas do que está sendo arrastado: o Kappa só as usa para fixar em Lugares (arrasto interno, nunca drop externo)
    function dragFolders(item) {
        var out = [];
        var paths = dragPaths(item);
        for (var i = 0; i < paths.length; i++) {
            for (var j = 0; j < entries.length; j++) {
                if (entries[j].path === paths[i] && entries[j].is_dir) { out.push(paths[i]); break; }
            }
        }
        return out;
    }
    function setDraggingFolders(list) {
        if (typeof app !== "undefined" && app) app.draggingFolders = list;
    }

    // Indicadores de arrasto: itens de origem esmaecidos aqui, "fantasma" sob o ponteiro e aviso em App
    property var draggingPaths: []
    readonly property var draggingSet: {
        var m = ({});
        for (var i = 0; i < draggingPaths.length; i++) m[draggingPaths[i]] = true;
        return m;
    }
    property url ghostUrl: ""

    function refreshGhost(item) {
        if (!item) return;
        ghost.name = item.name;
        ghost.isDir = item.is_dir === true;
        ghost.count = dragPaths(item).length;
        ghost.grabToImage(function(result) { root.ghostUrl = result.url; }, Qt.size(ghost.width, ghost.height));
    }
    function beginDrag(item) {
        var paths = dragPaths(item);
        root.draggingPaths = paths;
        setDraggingFolders(dragFolders(item));
        if (typeof app !== "undefined" && app) { app.draggingCount = paths.length; app.draggingPaths = paths; }
    }
    function endDrag() {
        root.draggingPaths = [];
        setDraggingFolders([]);
        if (typeof app !== "undefined" && app) { app.draggingCount = 0; app.draggingPaths = []; }
    }

    // Molde da imagem do arrasto (fora da tela)
    DragGhost {
        id: ghost
        x: -2000
        y: -2000
    }

    // Só `text/uri-list` (URIs file:// com cada trecho codificado): é o que gerenciadores de arquivos comuns enviam.
    // Terminais colam o caminho, chats e navegadores anexam o arquivo. Não se envia `text/plain` ao mesmo tempo:
    // alguns programas aceitam os dois e colariam o caminho duas vezes; além disso, um nome com quebra de linha
    // em texto puro viraria comando ao soltar num terminal, e a URI codificada não tem esse problema.
    function dragMime(item) {
        var uris = [];
        var paths = dragPaths(item);
        for (var i = 0; i < paths.length; i++) {
            var u = KappaSafe.fileUrl(paths[i]);
            if (u !== "") uris.push(u);
        }
        // O mime "application/x-kappa-paths" só marca que o arrasto saiu de uma janela do Kappa (sem dados próprios)
        return ({ "text/uri-list": uris.join("\r\n") + "\r\n", "application/x-kappa-paths": "1" });
    }

    // Pasta que esta lista mostra (destino de um arrasto solto no fundo da lista) e pedido de soltar arquivos
    property string folderPath: ""
    property int folderGen: 0
    // Geração já animada: a cascata só roda na troca de pasta, nunca na rolagem
    // (o ListView/GridView recria delegates ao rolar, e o onCompleted deles não pode reanimar).
    property int animatedGen: -1
    property real folderChangedAt: Date.now()
    onFolderPathChanged: {
        folderGen++;
        folderChangedAt = Date.now();
        _claimTimer.restart();
    }
    Component.onCompleted: _claimTimer.restart()
    Timer {
        id: _claimTimer
        interval: Motion.menu + Motion.staggerMax * Motion.stagger
        onTriggered: root.animatedGen = root.folderGen
    }
    signal dropRequested(var paths, string destDir)

    // Só aceita arrasto que nasceu no Kappa (app.draggingPaths); o conteúdo do drop é ignorado
    function canDropOn(dest) {
        return (typeof app !== "undefined" && app) ? app.canDropOn(dest) : false;
    }
    function dropOn(dest) {
        if (!canDropOn(dest)) return;
        root.dropRequested(app.draggingPaths.slice(), dest);
    }

    signal itemActivated(var item)
    signal itemClicked(var item, int modifiers)
    signal backgroundClicked()
    signal contextMenuRequested(var item, real posX, real posY)
    signal sortHeaderClicked(string field)

    onSelectedIndexChanged: {
        if (selectedIndex < 0) return;
        if (viewMode === "list") listView.positionViewAtIndex(selectedIndex, ListView.Contain);
        else if (viewMode === "grid") gridView.positionViewAtIndex(selectedIndex, GridView.Contain);
    }

    // Foco e encaminhamento de teclas para App
    Keys.forwardTo: (typeof app !== "undefined" && app) ? [app] : []
    Keys.onPressed: function(event) {
        if (typeof app !== "undefined" && app && app.handleKeyPress) {
            app.handleKeyPress(event);
        }
    }

    // Carregando a pasta (o Process da listagem está rodando). A barra só aparece se passar de 150 ms,
    // para pastas rápidas não piscarem.
    property bool loading: false
    property bool loadingShown: false
    onLoadingChanged: { if (loading) loadingDelay.restart(); else { loadingDelay.stop(); loadingShown = false; } }
    Timer { id: loadingDelay; interval: 150; onTriggered: root.loadingShown = root.loading }

    Item {
        id: loadingBar
        z: 50
        anchors { left: parent.left; right: parent.right; top: parent.top }
        height: 2
        clip: true
        opacity: root.loadingShown ? 1 : 0
        visible: opacity > 0
        Behavior on opacity { NumberAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }
        Rectangle { anchors.fill: parent; color: KappaTheme.line }
        Rectangle {
            id: loadingSweep
            width: parent.width * 0.28
            height: parent.height
            color: KappaTheme.sun
            NumberAnimation on x {
                running: loadingBar.visible && !Motion.reduced
                loops: Animation.Infinite
                from: -loadingSweep.width
                to: loadingBar.width
                duration: 900
                easing.type: Easing.InOutCubic
            }
        }
    }

    // Soltar no fundo da lista: destino é a pasta mostrada (útil no split view, de um painel para o outro)
    DropArea {
        id: paneDrop
        anchors.fill: parent
        keys: ["text/uri-list"]
        enabled: root.folderPath !== ""
        onEntered: function(drag) { app.adoptDrag(drag); drag.accepted = root.canDropOn(root.folderPath); }
        onExited: app.releaseDrag()
        onDropped: function(drop) { drop.accept(Qt.CopyAction); root.dropOn(root.folderPath); app.releaseDrag(); }
    }

    // Clique no fundo limpa seleção e abre menu de contexto da pasta fora de qualquer item
    MouseArea {
        id: rootBgMouse
        anchors.fill: parent
        z: 0
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        onClicked: function(mouse) {
            if (typeof app !== "undefined" && app) {
                app.forceActiveFocus();
            }
            if (mouse.button === Qt.RightButton) {
                var map = rootBgMouse.mapToItem(null, mouse.x, mouse.y);
                root.contextMenuRequested(null, map.x, map.y);
            } else {
                root.backgroundClicked();
            }
        }
    }

    // Decorações de Fundo: Cruzes Técnicas (+) do Figcraft (Reg marcas)
    TechCrosses {
        id: bgCrosses
    }

    // Linha técnica pontilhada na base
    Rectangle {
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 8
        anchors.left: parent.left
        anchors.leftMargin: 20
        anchors.right: parent.right
        anchors.rightMargin: 20
        height: 1
        color: KappaTheme.lineSoft
    }

    // Marca d'água monumental do Figcraft (Nó 143: 440x637 no canto inferior direito)
    // Entrada única ao abrir a janela: fade até 0.05 + scale 1.04->1
    Text {
        id: watermark
        textFormat: Text.PlainText
        anchors.right: parent.right
        anchors.rightMargin: -29
        anchors.bottom: parent.bottom
        anchors.bottomMargin: -120
        text: "河"
        font.family: Tokens.jp
        font.pixelSize: 440
        font.bold: true
        color: KappaTheme.ink
        opacity: 0
        scale: Motion.reduced ? 1 : 1.04
        visible: root.showWatermark
        z: 0
        Component.onCompleted: watermarkEnter.start()
        ParallelAnimation {
            id: watermarkEnter
            NumberAnimation { target: watermark; property: "opacity"; to: 0.05; duration: Motion.ms(900); easing.type: Motion.easeEmph }
            NumberAnimation { target: watermark; property: "scale"; to: 1; duration: Motion.ms(900); easing.type: Motion.easeEmph }
        }
    }

    // Cabeçalho de colunas (Apenas visível em modo lista)
    Rectangle {
        id: colHeader
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        height: root.viewMode === "list" ? 32 : 0
        color: KappaTheme.paper
        visible: root.viewMode === "list"

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: 20
            anchors.rightMargin: 20
            spacing: 0

            // Coluna NOME (Nó 55)
            Item {
                Layout.fillWidth: true
                Layout.fillHeight: true

                RowLayout {
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 6

                    Text {
                        textFormat: Text.PlainText
                        text: {
                            if (root.sortField === "name") {
                                return (root.isPt ? "NOME " : "NAME ") + (root.sortDirection === "asc" ? "↑" : "↓");
                            }
                            return root.isPt ? "NOME" : "NAME";
                        }
                        font.family: Tokens.ui
                        font.pixelSize: 11
                        font.bold: root.sortField === "name"
                        color: root.sortField === "name" ? KappaTheme.sun : KappaTheme.inkFaint
                    }
                }

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.sortHeaderClicked("name")
                }
            }

            // Coluna TIPO (Nó 580 / Nó 3270)
            Item {
                visible: root.showTypeColumn
                Layout.preferredWidth: 150
                Layout.fillHeight: true

                RowLayout {
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 6

                    Text {
                        textFormat: Text.PlainText
                        text: {
                            if (root.sortField === "type") {
                                return (root.isPt ? "TIPO " : "TYPE ") + (root.sortDirection === "asc" ? "↑" : "↓");
                            }
                            return root.isPt ? "TIPO" : "TYPE";
                        }
                        font.family: Tokens.ui
                        font.pixelSize: 11
                        font.bold: root.sortField === "type"
                        color: root.sortField === "type" ? KappaTheme.sun : KappaTheme.inkFaint
                    }
                }

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.sortHeaderClicked("type")
                }
            }

            // Coluna MODIFICADO (Nó 56 / Nó 2989)
            Item {
                Layout.preferredWidth: 160
                Layout.fillHeight: true

                RowLayout {
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 6

                    Text {
                        textFormat: Text.PlainText
                        text: {
                            if (root.sortField === "modified") {
                                return (root.isPt ? "MODIFICADO " : "MODIFIED ") + (root.sortDirection === "asc" ? "↑" : "↓");
                            }
                            return root.isPt ? "MODIFICADO" : "MODIFIED";
                        }
                        font.family: Tokens.ui
                        font.pixelSize: 11
                        font.bold: root.sortField === "modified"
                        color: root.sortField === "modified" ? KappaTheme.sun : KappaTheme.inkFaint
                    }
                }

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.sortHeaderClicked("modified")
                }
            }

            // Coluna TAMANHO (Nó 57 / Nó 3131)
            Item {
                Layout.preferredWidth: 100
                Layout.fillHeight: true

                RowLayout {
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 6

                    Text {
                        textFormat: Text.PlainText
                        text: {
                            if (root.sortField === "size") {
                                return (root.isPt ? "TAMANHO " : "SIZE ") + (root.sortDirection === "asc" ? "↑" : "↓");
                            }
                            return root.isPt ? "TAMANHO" : "SIZE";
                        }
                        font.family: Tokens.ui
                        font.pixelSize: 11
                        font.bold: root.sortField === "size"
                        color: root.sortField === "size" ? KappaTheme.sun : KappaTheme.inkFaint
                    }
                }

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.sortHeaderClicked("size")
                }
            }
        }

        Rectangle {
            anchors.bottom: parent.bottom
            anchors.left: parent.left
            anchors.right: parent.right
            height: 1
            color: KappaTheme.line
        }

        Behavior on height {
            NumberAnimation { duration: Motion.menu; easing.type: Motion.easeEmph }
        }
    }

    // Modo LISTA
    ListView {
        id: listView
        z: 1
        anchors.top: colHeader.bottom
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        visible: root.viewMode === "list"
        opacity: root.viewMode === "list" ? 1.0 : 0.0
        clip: true
        model: root.entries

        // Espaço vazio abaixo dos itens captura cliques para menu de contexto da pasta e foco
        footer: Item {
            id: listFooter
            width: listView.width
            height: Math.max(listView.height - (listView.count * 48), 100)
            MouseArea {
                anchors.fill: parent
                acceptedButtons: Qt.LeftButton | Qt.RightButton
                onClicked: function(mouse) {
                    if (typeof app !== "undefined" && app) {
                        app.forceActiveFocus();
                    }
                    if (mouse.button === Qt.RightButton) {
                        var map = mapToItem(null, mouse.x, mouse.y);
                        root.contextMenuRequested(null, map.x, map.y);
                    } else {
                        root.backgroundClicked();
                    }
                }
            }
        }

        // Agrupamento por Tipo (Frame 2710: Secao PASTAS, Secao IMAGENS, Secao DOCUMENTOS)
        section.property: root.groupByType ? "section_label" : ""
        section.criteria: ViewSection.FullString
        section.delegate: Rectangle {
            width: listView.width
            height: 32
            color: "transparent"

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 20
                anchors.rightMargin: 20
                spacing: 10

                Text {
                    textFormat: Text.PlainText
                    text: "//"
                    font.family: Tokens.mono
                    font.pixelSize: 11
                    color: KappaTheme.sun
                }

                Text {
                    textFormat: Text.PlainText
                    text: section
                    font.family: Tokens.ui
                    font.pixelSize: 11
                    font.bold: true
                    color: KappaTheme.ink
                }

                Rectangle {
                    Layout.fillWidth: true
                    height: 1
                    color: KappaTheme.line

                    Rectangle {
                        anchors.right: parent.right
                        anchors.top: parent.top
                        width: 1
                        height: 5
                        color: KappaTheme.lineStrong
                    }
                }
            }
        }

        delegate: Rectangle {
            id: rowDelegate
            required property var modelData
            required property int index

            width: listView.width
            height: 48
            radius: Math.min(root.effectiveRadius, 4)
            readonly property bool isSelected: root.selectedSet[modelData.path] === true
            color: {
                if (isSelected) return KappaTheme.tint10;
                return rowMouse.containsMouse ? KappaTheme.tint5 : "transparent";
            }
            Behavior on color { ColorAnimation { duration: Motion.select; easing.type: Motion.easeOut } }
            scale: rowMouse.pressed ? Motion.pressScale : 1
            Behavior on scale { NumberAnimation { duration: Motion.press; easing.type: Motion.easeOut } }

            // Cascata só na troca de pasta (folderGen): primeiros staggerMax, sem repetir na rolagem/reuso
            readonly property bool _cascade: index < Motion.staggerMax
            property int _genSeen: -1
            property real _enter: 1
            Component.onCompleted: {
                _genSeen = root.folderGen;
                var _fresh = (Date.now() - root.folderChangedAt) <= (Motion.menu + Motion.staggerMax * Motion.stagger);
                if (_cascade && (root.folderGen !== root.animatedGen || _fresh)) { _enter = 0; _enterTimer.restart(); }
                else _enter = 1;
            }
            Timer {
                id: _enterTimer
                interval: rowDelegate._cascade ? index * Motion.stagger : 0
                onTriggered: rowDelegate._enter = 1
            }
            Connections {
                target: root
                function onFolderGenChanged() {
                    if (rowDelegate._genSeen !== root.folderGen) {
                        rowDelegate._genSeen = root.folderGen;
                        if (rowDelegate._cascade) { rowDelegate._enter = 0; _enterTimer.restart(); }
                        else rowDelegate._enter = 1;
                    }
                }
            }
            Behavior on _enter { NumberAnimation { duration: Motion.menu; easing.type: Motion.easeOut } }
            transform: Translate { y: 6 * (1 - rowDelegate._enter) }

            Drag.dragType: Drag.Automatic
            Drag.supportedActions: Qt.CopyAction
            Drag.proposedAction: Qt.CopyAction
            Drag.mimeData: root.dragMime(modelData)
            Drag.active: rowDrag.active && !(typeof app !== "undefined" && app && app.pickerMode)
            Drag.imageSource: root.ghostUrl
            Drag.hotSpot: Qt.point(24, 22)
            Drag.onDragStarted: root.beginDrag(modelData)
            Drag.onDragFinished: root.endDrag()

            // Indicador de arrasto: o item de origem esmaece enquanto os arquivos estão "no ar"
            readonly property bool beingDragged: root.draggingSet[modelData.path] === true
            property real _dragOpacity: beingDragged ? 0.4 : 1
            opacity: _dragOpacity * _enter
            Behavior on _dragOpacity { NumberAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }
            // Prepara a imagem que acompanha o ponteiro antes de o arrasto começar
            readonly property bool pointerOver: rowMouse.containsMouse
            onPointerOverChanged: if (pointerOver) root.refreshGhost(modelData)
            DragHandler {
                id: rowDrag
                target: null
                acceptedButtons: Qt.LeftButton
                dragThreshold: 10
                onActiveChanged: if (active && root.selectedSet[modelData.path] !== true) root.itemClicked(modelData, 0)
            }

            // Soltar arquivos do próprio Kappa nesta pasta: pergunta se copia ou move
            DropArea {
                id: folderDrop
                z: 5
                anchors.fill: parent
                keys: ["text/uri-list"]
                enabled: modelData.is_dir === true && !beingDragged
                onEntered: function(drag) { app.adoptDrag(drag); drag.accepted = root.canDropOn(modelData.path); }
                onExited: app.releaseDrag()
                onDropped: function(drop) { drop.accept(Qt.CopyAction); root.dropOn(modelData.path); app.releaseDrag(); }
                Rectangle {
                    anchors.fill: parent
                    visible: folderDrop.containsDrag
                    radius: parent.parent.radius
                    color: KappaTheme.tint10
                    border.width: 1
                    border.color: KappaTheme.sun
                }
            }

            // Marcador de seleção: barra de 2px na lateral (seleções contíguas se fundem)
            Rectangle {
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                width: 2
                height: parent.height - 16
                radius: 1
                color: KappaTheme.sun
                opacity: isSelected ? 1 : 0
                Behavior on opacity { NumberAnimation { duration: Motion.select; easing.type: Motion.easeOut } }
            }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 20
                anchors.rightMargin: 20
                spacing: 0

                // Coluna Nome + Ícone
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 12

                    Text {
                        textFormat: Text.PlainText
                        text: {
                            if (modelData.is_dir) return "󰉋";
                            switch(modelData.icon_name) {
                                case "doc": return "󰈙";
                                case "img": return "󰋩";
                                case "music": return "󰎆";
                                case "video": return "󰕧";
                                case "code": return "󰅩";
                                case "archive": return "󰛫";
                                default: return "󰈔";
                            }
                        }
                        font.family: Tokens.mono
                        font.pixelSize: 16
                        color: modelData.is_dir ? KappaTheme.sun : KappaTheme.inkDim
                    }

                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        text: modelData.name
                        font.family: Tokens.ui
                        font.pixelSize: 13
                        font.bold: modelData.is_dir
                        id: nameText_rowMouse
                        color: isSelected ? KappaTheme.ink : (modelData.is_dir ? KappaTheme.ink : KappaTheme.inkDim)
                        elide: Text.ElideRight
                        NameTip { text: modelData.name; shown: rowMouse.containsMouse && nameText_rowMouse.truncated }
                    }
                }

                // Coluna Tipo
                Text {
                    textFormat: Text.PlainText
                    visible: root.showTypeColumn
                    Layout.preferredWidth: 150
                    text: root.formatFileType(modelData)
                    font.family: Tokens.ui
                    font.pixelSize: 12
                    color: isSelected ? KappaTheme.ink : KappaTheme.inkDim
                    elide: Text.ElideRight
                }

                // Coluna Modificado
                Text {
                    textFormat: Text.PlainText
                    Layout.preferredWidth: 160
                    text: modelData.modified_formatted
                    font.family: Tokens.ui
                    font.pixelSize: 12
                    color: KappaTheme.inkFaint
                }

                // Coluna Tamanho
                Text {
                    textFormat: Text.PlainText
                    Layout.preferredWidth: 100
                    text: modelData.size_formatted
                    font.family: Tokens.mono
                    font.pixelSize: 12
                    color: KappaTheme.inkFaint
                }
            }

            MouseArea {
                id: rowMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                acceptedButtons: Qt.LeftButton | Qt.RightButton
                onClicked: function(mouse) {
                    if (mouse.button === Qt.RightButton && root.selectedSet[modelData.path] === true) {
                        // botão direito sobre item já selecionado preserva a seleção múltipla
                    } else {
                        root.itemClicked(modelData, mouse.modifiers);
                    }
                    if (typeof app !== "undefined" && app) {
                        app.forceActiveFocus();
                    }
                    if (mouse.button === Qt.RightButton) {
                        var map = rowMouse.mapToItem(null, mouse.x, mouse.y);
                        root.contextMenuRequested(modelData, map.x, map.y);
                    }
                }
                onDoubleClicked: function(mouse) {
                    if (mouse.button === Qt.LeftButton) {
                        root.itemActivated(modelData);
                    }
                }
            }

        }

        Behavior on opacity {
            NumberAnimation { duration: Motion.menu; easing.type: Motion.easeOut }
        }
    }

    // Modo GRADE (Grid oficial - Nós 908 a 966 do Figcraft)
    GridView {
        id: gridView
        z: 1
        anchors.top: parent.top
        anchors.topMargin: 20
        anchors.left: parent.left
        anchors.leftMargin: 24
        anchors.right: parent.right
        anchors.rightMargin: 24
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 24
        visible: root.viewMode === "grid"
        opacity: root.viewMode === "grid" ? 1.0 : 0.0
        clip: true
        cellWidth: 184
        cellHeight: 196
        model: root.entries

        // Espaço vazio abaixo dos cards captura cliques para menu de contexto da pasta e foco
        footer: Item {
            id: gridFooter
            width: gridView.width
            height: {
                var cols = Math.max(1, Math.floor(gridView.width / gridView.cellWidth));
                var rows = Math.ceil(gridView.count / cols);
                var totalGridHeight = rows * gridView.cellHeight;
                return Math.max(gridView.height - totalGridHeight, 100);
            }
            MouseArea {
                anchors.fill: parent
                acceptedButtons: Qt.LeftButton | Qt.RightButton
                onClicked: function(mouse) {
                    if (typeof app !== "undefined" && app) {
                        app.forceActiveFocus();
                    }
                    if (mouse.button === Qt.RightButton) {
                        var map = mapToItem(null, mouse.x, mouse.y);
                        root.contextMenuRequested(null, map.x, map.y);
                    } else {
                        root.backgroundClicked();
                    }
                }
            }
        }

        delegate: Rectangle {
            id: tileBox
            required property var modelData
            required property int index

            width: 168
            height: 176
            x: 8
            y: 8
            radius: root.effectiveRadius
            readonly property bool isSelected: root.selectedSet[modelData.path] === true
            color: {
                if (isSelected) return KappaTheme.tint10;
                return gridMouse.containsMouse ? KappaTheme.tint10 : KappaTheme.tint5;
            }
            Behavior on color { ColorAnimation { duration: Motion.select; easing.type: Motion.easeOut } }
            Behavior on border.color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }
            scale: gridMouse.pressed ? Motion.pressScale : 1
            Behavior on scale { NumberAnimation { duration: Motion.press; easing.type: Motion.easeOut } }

            // Cascata só na troca de pasta (folderGen): primeiros staggerMax, sem repetir na rolagem/reuso
            readonly property bool _cascade: index < Motion.staggerMax
            property int _genSeen: -1
            property real _enter: 1
            property string _thumbKey: ""
            function syncThumbQueue() {
                var nextKey = (root.viewMode === "grid" && root.isThumbTarget(modelData)) ? root.thumbKey(modelData) : "";
                if (_thumbKey !== "" && _thumbKey !== nextKey) root.dequeueThumb(_thumbKey);
                _thumbKey = nextKey;
                if (nextKey !== "") root.enqueueThumb(modelData);
            }
            onModelDataChanged: syncThumbQueue()
            Component.onDestruction: {
                if (_thumbKey !== "") root.dequeueThumb(_thumbKey);
            }

            Component.onCompleted: {
                _genSeen = root.folderGen;
                var _fresh = (Date.now() - root.folderChangedAt) <= (Motion.menu + Motion.staggerMax * Motion.stagger);
                if (_cascade && (root.folderGen !== root.animatedGen || _fresh)) { _enter = 0; _enterTimer.restart(); }
                else _enter = 1;
                syncThumbQueue();
            }
            Timer {
                id: _enterTimer
                interval: tileBox._cascade ? index * Motion.stagger : 0
                onTriggered: tileBox._enter = 1
            }
            Connections {
                target: root
                function onFolderGenChanged() {
                    if (tileBox._genSeen !== root.folderGen) {
                        tileBox._genSeen = root.folderGen;
                        if (tileBox._cascade) { tileBox._enter = 0; _enterTimer.restart(); }
                        else tileBox._enter = 1;
                    }
                }
                function onViewModeChanged() {
                    tileBox.syncThumbQueue();
                }
            }
            Behavior on _enter { NumberAnimation { duration: Motion.menu; easing.type: Motion.easeOut } }
            transform: Translate { y: 6 * (1 - tileBox._enter) }

            Drag.dragType: Drag.Automatic
            Drag.supportedActions: Qt.CopyAction
            Drag.proposedAction: Qt.CopyAction
            Drag.mimeData: root.dragMime(modelData)
            Drag.active: gridDrag.active && !(typeof app !== "undefined" && app && app.pickerMode)
            Drag.imageSource: root.ghostUrl
            Drag.hotSpot: Qt.point(24, 22)
            Drag.onDragStarted: root.beginDrag(modelData)
            Drag.onDragFinished: root.endDrag()

            // Indicador de arrasto: o item de origem esmaece enquanto os arquivos estão "no ar"
            readonly property bool beingDragged: root.draggingSet[modelData.path] === true
            property real _dragOpacity: beingDragged ? 0.4 : 1
            opacity: _dragOpacity * _enter
            Behavior on _dragOpacity { NumberAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }
            // Prepara a imagem que acompanha o ponteiro antes de o arrasto começar
            readonly property bool pointerOver: gridMouse.containsMouse
            onPointerOverChanged: if (pointerOver) root.refreshGhost(modelData)
            DragHandler {
                id: gridDrag
                target: null
                acceptedButtons: Qt.LeftButton
                dragThreshold: 10
                onActiveChanged: if (active && root.selectedSet[modelData.path] !== true) root.itemClicked(modelData, 0)
            }
            border.width: 1
            border.color: {
                if (isSelected) return KappaTheme.sun;
                return gridMouse.containsMouse ? KappaTheme.lineStrong : KappaTheme.line;
            }

            // Soltar arquivos do próprio Kappa nesta pasta: pergunta se copia ou move
            DropArea {
                id: folderDrop
                z: 5
                anchors.fill: parent
                keys: ["text/uri-list"]
                enabled: modelData.is_dir === true && !beingDragged
                onEntered: function(drag) { app.adoptDrag(drag); drag.accepted = root.canDropOn(modelData.path); }
                onExited: app.releaseDrag()
                onDropped: function(drop) { drop.accept(Qt.CopyAction); root.dropOn(modelData.path); app.releaseDrag(); }
                Rectangle {
                    anchors.fill: parent
                    visible: folderDrop.containsDrag
                    radius: parent.parent.radius
                    color: KappaTheme.tint10
                    border.width: 1
                    border.color: KappaTheme.sun
                }
            }

            // Ticks técnicos de calibração nos 4 cantos quando selecionado (Nó 919 do Figcraft):
            // cada canto é um arco que acompanha o radius do card (L reto saía para fora da curva)
            Shape {
                id: cornerTicks
                anchors.fill: parent
                opacity: tileBox.isSelected ? 1 : 0
                visible: opacity > 0
                Behavior on opacity { NumberAnimation { duration: Motion.select; easing.type: Motion.easeOut } }
                preferredRendererType: Shape.CurveRenderer
                property real tickOff: tileBox.isSelected ? 0.5 : 3.5
                Behavior on tickOff { NumberAnimation { duration: Motion.select; easing.type: Motion.easeOut } }
                readonly property real o: tickOff
                readonly property real r: Math.max(0, Math.min(tileBox.radius, 30) - 0.5)
                readonly property real len: 7
                readonly property real w: width
                readonly property real h: height

                ShapePath {
                    strokeColor: KappaTheme.sun
                    strokeWidth: 1
                    fillColor: "transparent"
                    startX: cornerTicks.o
                    startY: cornerTicks.o + cornerTicks.r + cornerTicks.len
                    PathLine { x: cornerTicks.o; y: cornerTicks.o + cornerTicks.r }
                    PathArc { x: cornerTicks.o + cornerTicks.r; y: cornerTicks.o; radiusX: cornerTicks.r; radiusY: cornerTicks.r; direction: PathArc.Clockwise }
                    PathLine { x: cornerTicks.o + cornerTicks.r + cornerTicks.len; y: cornerTicks.o }
                }
                ShapePath {
                    strokeColor: KappaTheme.sun
                    strokeWidth: 1
                    fillColor: "transparent"
                    startX: cornerTicks.w - cornerTicks.o - cornerTicks.r - cornerTicks.len
                    startY: cornerTicks.o
                    PathLine { x: cornerTicks.w - cornerTicks.o - cornerTicks.r; y: cornerTicks.o }
                    PathArc { x: cornerTicks.w - cornerTicks.o; y: cornerTicks.o + cornerTicks.r; radiusX: cornerTicks.r; radiusY: cornerTicks.r; direction: PathArc.Clockwise }
                    PathLine { x: cornerTicks.w - cornerTicks.o; y: cornerTicks.o + cornerTicks.r + cornerTicks.len }
                }
                ShapePath {
                    strokeColor: KappaTheme.sun
                    strokeWidth: 1
                    fillColor: "transparent"
                    startX: cornerTicks.w - cornerTicks.o
                    startY: cornerTicks.h - cornerTicks.o - cornerTicks.r - cornerTicks.len
                    PathLine { x: cornerTicks.w - cornerTicks.o; y: cornerTicks.h - cornerTicks.o - cornerTicks.r }
                    PathArc { x: cornerTicks.w - cornerTicks.o - cornerTicks.r; y: cornerTicks.h - cornerTicks.o; radiusX: cornerTicks.r; radiusY: cornerTicks.r; direction: PathArc.Clockwise }
                    PathLine { x: cornerTicks.w - cornerTicks.o - cornerTicks.r - cornerTicks.len; y: cornerTicks.h - cornerTicks.o }
                }
                ShapePath {
                    strokeColor: KappaTheme.sun
                    strokeWidth: 1
                    fillColor: "transparent"
                    startX: cornerTicks.o + cornerTicks.r + cornerTicks.len
                    startY: cornerTicks.h - cornerTicks.o
                    PathLine { x: cornerTicks.o + cornerTicks.r; y: cornerTicks.h - cornerTicks.o }
                    PathArc { x: cornerTicks.o; y: cornerTicks.h - cornerTicks.o - cornerTicks.r; radiusX: cornerTicks.r; radiusY: cornerTicks.r; direction: PathArc.Clockwise }
                    PathLine { x: cornerTicks.o; y: cornerTicks.h - cornerTicks.o - cornerTicks.r - cornerTicks.len }
                }
            }

            ColumnLayout {
                anchors.fill: parent
                anchors.margins: 8
                spacing: 8

                // Miniatura do Arquivo / Pasta (Nó 910: 152x100)
                Rectangle {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 100
                    radius: root.effectiveRadius
                    color: KappaTheme.paperLift
                    border.width: 1
                    border.color: KappaTheme.lineSoft
                    clip: true

                    // Preview de Imagem real se for kind === "image" (exceto .svg que causa erro de decodificação)
                    Image {
                        anchors.fill: parent
                        source: KappaSafe.previewUrl(modelData)
                        sourceSize: Qt.size(304, 200)
                        cache: false
                        fillMode: Image.PreserveAspectCrop
                        asynchronous: true
                        visible: modelData.kind === "image" && status === Image.Ready
                    }

                    // Se for Pasta (Nó 911: Pasta grande 44x44)
                    Text {
                        textFormat: Text.PlainText
                        anchors.centerIn: parent
                        visible: modelData.is_dir
                        text: "󰉋"
                        font.family: Tokens.mono
                        font.pixelSize: 44
                        color: KappaTheme.sun
                    }

                    // Se for Código ou Documento: Linhas de blueprint técnicas (Nó 927 do Figcraft)
                    Column {
                        anchors.centerIn: parent
                        spacing: 7
                        visible: !modelData.is_dir && (modelData.kind === "code" || modelData.kind === "document")

                        Rectangle { width: 60; height: 3; color: KappaTheme.lineStrong }
                        Rectangle { width: 100; height: 3; color: KappaTheme.line }
                        Rectangle { width: 84; height: 3; color: KappaTheme.line }
                        Rectangle { width: 40; height: 3; color: KappaTheme.line }
                        Rectangle { width: 92; height: 3; color: KappaTheme.lineSoft }
                    }

                    // Se for Áudio (Nó 967)
                    Text {
                        textFormat: Text.PlainText
                        anchors.centerIn: parent
                        visible: !modelData.is_dir && modelData.kind === "audio"
                        text: "󰎆"
                        font.family: Tokens.mono
                        font.pixelSize: 38
                        color: KappaTheme.sun
                    }

                    // Se for Vídeo
                    Text {
                        textFormat: Text.PlainText
                        anchors.centerIn: parent
                        visible: !modelData.is_dir && modelData.kind === "video"
                        text: "󰕧"
                        font.family: Tokens.mono
                        font.pixelSize: 38
                        color: KappaTheme.sun
                    }

                    // Se for Arquivo Comprimido
                    Text {
                        textFormat: Text.PlainText
                        anchors.centerIn: parent
                        visible: !modelData.is_dir && modelData.kind === "archive"
                        text: "󰛫"
                        font.family: Tokens.mono
                        font.pixelSize: 38
                        color: KappaTheme.inkDim
                    }

                    // Se for Outro Arquivo genérico
                    Text {
                        textFormat: Text.PlainText
                        anchors.centerIn: parent
                        visible: !modelData.is_dir && modelData.kind !== "image" && modelData.kind !== "code" && modelData.kind !== "document" && modelData.kind !== "audio" && modelData.kind !== "video" && modelData.kind !== "archive"
                        text: "󰈔"
                        font.family: Tokens.mono
                        font.pixelSize: 38
                        color: KappaTheme.inkDim
                    }

                    // Fallback para imagem que ainda não carregou
                    Text {
                        textFormat: Text.PlainText
                        anchors.centerIn: parent
                        visible: modelData.kind === "image" && (!parent.children[0].visible || parent.children[0].status !== Image.Ready)
                        text: "󰋩"
                        font.family: Tokens.mono
                        font.pixelSize: 38
                        color: KappaTheme.sun
                    }

                    // Miniatura assíncrona de vídeo e PDF (por cima do blueprint/ícone)
                    Image {
                        id: thumbImg
                        anchors.fill: parent
                        source: root.isThumbTarget(modelData) ? root.thumbUrlFor(modelData) : ""
                        sourceSize: Qt.size(304, 200)
                        cache: false
                        fillMode: Image.PreserveAspectCrop
                        asynchronous: true
                        opacity: status === Image.Ready ? 1 : 0
                        visible: opacity > 0
                        Behavior on opacity { NumberAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }
                    }

                    // Selo mono discreto no canto para miniatura de vídeo
                    Rectangle {
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        anchors.margins: 6
                        width: 20
                        height: 18
                        radius: Math.min(root.effectiveRadius, 4)
                        color: KappaTheme.paper
                        opacity: 0.88
                        border.width: 1
                        border.color: KappaTheme.lineStrong
                        visible: !modelData.is_dir && modelData.kind === "video" && thumbImg.status === Image.Ready

                        Text {
                            textFormat: Text.PlainText
                            anchors.centerIn: parent
                            text: "▶"
                            font.family: Tokens.mono
                            font.pixelSize: 9
                            color: KappaTheme.sun
                        }
                    }
                }

                // Nome do Arquivo / Pasta (Nó 912: 14px Space Grotesk)
                Text {
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    text: modelData.name
                    font.family: Tokens.ui
                    font.pixelSize: 13
                    font.bold: modelData.is_dir
                    id: nameText_gridMouse
                    color: KappaTheme.ink
                    elide: Text.ElideRight
                    maximumLineCount: 1
                    NameTip { text: modelData.name; shown: gridMouse.containsMouse && nameText_gridMouse.truncated }
                }

                // Metadados (Nó 913: 11px SpaceMono Nerd Font)
                Text {
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    text: {
                        var sz = modelData.is_dir ? "—" : modelData.size_formatted;
                        return modelData.modified_formatted + " · " + sz;
                    }
                    font.family: Tokens.mono
                    font.pixelSize: 11
                    color: KappaTheme.inkFaint
                    elide: Text.ElideRight
                }
            }

            MouseArea {
                id: gridMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                acceptedButtons: Qt.LeftButton | Qt.RightButton
                onClicked: function(mouse) {
                    if (mouse.button === Qt.RightButton && root.selectedSet[modelData.path] === true) {
                        // botão direito sobre item já selecionado preserva a seleção múltipla
                    } else {
                        root.itemClicked(modelData, mouse.modifiers);
                    }
                    if (typeof app !== "undefined" && app) {
                        app.forceActiveFocus();
                    }
                    if (mouse.button === Qt.RightButton) {
                        var map = gridMouse.mapToItem(null, mouse.x, mouse.y);
                        root.contextMenuRequested(modelData, map.x, map.y);
                    }
                }
                onDoubleClicked: function(mouse) {
                    if (mouse.button === Qt.LeftButton) {
                        root.itemActivated(modelData);
                    }
                }
            }

        }

        Behavior on opacity {
            NumberAnimation { duration: Motion.menu; easing.type: Motion.easeOut }
        }
    }

    // Contorno do painel de destino durante o arrasto
    Rectangle {
        z: 30
        anchors.fill: parent
        anchors.margins: 2
        color: "transparent"
        radius: root.effectiveRadius
        border.width: 1
        border.color: KappaTheme.sun
        opacity: paneDrop.containsDrag ? 1 : 0
        visible: opacity > 0
        Behavior on opacity { NumberAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }
    }
}
