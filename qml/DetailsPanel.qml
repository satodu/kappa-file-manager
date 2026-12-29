import QtQuick
import QtQuick.Layouts
import Quickshell.Io
import "Kappa/Ui/Singletons"

Rectangle {
    id: root
    width: 340
    color: KappaTheme.paperLift
    clip: true

    property var fileItem: null
    property bool isOpen: false
    readonly property bool isPt: I18n.lang.startsWith("pt")
    readonly property int effectiveRadius: (typeof app !== "undefined" && app && app.systemRadius !== undefined) ? app.systemRadius : Tokens.radius

    property var paletteColors: []
    property string dirSizePhase: "idle" // idle | loading | done | empty
    property var dirSizeResult: null
    property string dirSizeTarget: ""

    // Permissões, dono e SHA-256: leitura pelo backend; o chmod também passa por ele
    property var propsData: null
    property string propsPhase: "idle" // idle | loading | done | empty
    property string propsTarget: ""
    property string shaPhase: "idle" // idle | loading | done | empty
    property string shaHash: ""
    property string shaTarget: ""
    readonly property bool canChmod: propsData !== null && propsData.can_chmod === true

    onFileItemChanged: {
        resetDirSize();
        resetProps();
        loadProps();
    }
    onIsOpenChanged: {
        if (!isOpen) {
            resetDirSize();
            resetProps();
        } else {
            loadProps();
        }
    }

    function canRunBackend() {
        return typeof app !== "undefined" && app && app.backendBin;
    }

    // Troca de seleção cancela tudo que estiver em andamento
    function resetProps() {
        if (propsProc.running) propsProc.running = false;
        if (shaProc.running) shaProc.running = false;
        if (chmodProc.running) chmodProc.running = false;
        root.propsData = null;
        root.propsPhase = "idle";
        root.propsTarget = "";
        root.shaPhase = "idle";
        root.shaHash = "";
        root.shaTarget = "";
    }

    function loadProps() {
        if (!root.fileItem || !root.isOpen) return;
        if (!root.canRunBackend()) {
            root.propsPhase = "empty";
            return;
        }
        if (propsProc.running) propsProc.running = false;
        root.propsTarget = root.fileItem.path;
        root.propsPhase = "loading";
        propsProc.command = [app.backendBin, "--props-json", root.propsTarget];
        propsProc.running = true;
    }

    function requestSha() {
        if (!root.fileItem || root.fileItem.is_dir) return;
        if (!root.canRunBackend()) {
            root.shaPhase = "empty";
            return;
        }
        if (shaProc.running) shaProc.running = false;
        root.shaTarget = root.fileItem.path;
        root.shaHash = "";
        root.shaPhase = "loading";
        shaProc.command = [app.backendBin, "--sha256", root.shaTarget];
        shaProc.running = true;
    }

    // who: 0 dono, 1 grupo, 2 outros; k: 0 ler, 1 escrever, 2 executar
    function permOn(who, k) {
        if (!root.propsData) return false;
        return ((parseInt(root.propsData.mode, 8) >> ((2 - who) * 3 + (2 - k))) & 1) === 1;
    }

    function toggleBit(who, k) {
        if (!root.canChmod || chmodProc.running || !root.canRunBackend()) return;
        var next = (parseInt(root.propsData.mode, 8) & 511) ^ (1 << ((2 - who) * 3 + (2 - k)));
        var oct = next.toString(8);
        while (oct.length < 3) oct = "0" + oct;
        chmodProc.command = [app.backendBin, "--chmod", root.propsTarget, oct];
        chmodProc.running = true;
    }

    function resetDirSize() {
        if (dirSizeProc.running) dirSizeProc.running = false;
        root.dirSizePhase = "idle";
        root.dirSizeResult = null;
        root.dirSizeTarget = "";
    }

    function requestDirSize() {
        if (!root.fileItem || !root.fileItem.is_dir) return;
        if (typeof app === "undefined" || !app || !app.backendBin) {
            root.dirSizePhase = "empty";
            return;
        }
        if (dirSizeProc.running) dirSizeProc.running = false;
        root.dirSizeTarget = root.fileItem.path;
        root.dirSizeResult = null;
        root.dirSizePhase = "loading";
        dirSizeProc.command = [app.backendBin, "--dir-size-json", root.dirSizeTarget];
        dirSizeProc.running = true;
    }

    function formatDirBytes(bytes) {
        var b = Number(bytes || 0);
        var sep = root.isPt ? "," : ".";
        if (b < 1024) return b + " B";
        if (b < 1024 * 1024) return (b / 1024).toFixed(1).replace(".", sep) + " KB";
        if (b < 1024 * 1024 * 1024) return (b / (1024 * 1024)).toFixed(1).replace(".", sep) + " MB";
        return (b / (1024 * 1024 * 1024)).toFixed(1).replace(".", sep) + " GB";
    }

    function formatCount(n) {
        var sep = root.isPt ? "." : ",";
        return String(Math.floor(Number(n || 0))).replace(/\B(?=(\d{3})+(?!\d))/g, sep);
    }

    function formatDirSizeText(res) {
        if (!res) return "—";
        var f = Number(res.files || 0);
        var d = Number(res.dirs || 0);
        var filesLabel = root.isPt ? (f === 1 ? "arquivo" : "arquivos") : (f === 1 ? "file" : "files");
        var dirsLabel = root.isPt ? (d === 1 ? "pasta" : "pastas") : (d === 1 ? "folder" : "folders");
        var text = root.formatDirBytes(res.bytes) + " · " + root.formatCount(f) + " " + filesLabel + " · " + root.formatCount(d) + " " + dirsLabel;
        if (res.partial) text += root.isPt ? " (parcial)" : " (partial)";
        return text;
    }

    Process {
        id: dirSizeProc
        stdout: StdioCollector {
            onStreamFinished: {
                if (!root.fileItem || root.fileItem.path !== root.dirSizeTarget) return;
                var raw = (this.text || "").trim();
                if (raw === "") {
                    root.dirSizePhase = "empty";
                    root.dirSizeResult = null;
                    return;
                }
                try {
                    var parsed = JSON.parse(raw);
                    if (parsed && typeof parsed.bytes === "number") {
                        root.dirSizeResult = parsed;
                        root.dirSizePhase = "done";
                    } else {
                        root.dirSizePhase = "empty";
                    }
                } catch (e) {
                    root.dirSizePhase = "empty";
                }
            }
        }
        onExited: function(exitCode) {
            if (root.dirSizePhase === "loading") {
                root.dirSizePhase = "empty";
            }
        }
    }

    Process {
        id: propsProc
        stdout: StdioCollector {
            onStreamFinished: {
                if (!root.fileItem || root.fileItem.path !== root.propsTarget) return;
                var parsed = null;
                try { parsed = JSON.parse((this.text || "").trim()); } catch (e) { parsed = null; }
                if (parsed && parsed.ok === true && typeof parsed.mode === "string") {
                    root.propsData = parsed;
                    root.propsPhase = "done";
                } else {
                    root.propsData = null;
                    root.propsPhase = "empty";
                }
            }
        }
        onExited: function(exitCode) {
            if (root.propsPhase === "loading") root.propsPhase = "empty";
        }
    }

    Process {
        id: shaProc
        stdout: StdioCollector {
            onStreamFinished: {
                if (!root.fileItem || root.fileItem.path !== root.shaTarget) return;
                var parsed = null;
                try { parsed = JSON.parse((this.text || "").trim()); } catch (e) { parsed = null; }
                if (parsed && parsed.ok === true && /^[0-9a-f]{64}$/.test(parsed.sha256 || "")) {
                    root.shaHash = parsed.sha256;
                    root.shaPhase = "done";
                } else {
                    root.shaPhase = "empty";
                }
            }
        }
        onExited: function(exitCode) {
            if (root.shaPhase === "loading") root.shaPhase = "empty";
        }
    }

    // Só altera o bit; ao sair relê o estado real do arquivo
    Process {
        id: chmodProc
        onExited: function(exitCode) {
            root.loadProps();
        }
    }

    // Quantiza em 4 bits por canal, conta e escolhe as mais frequentes que se distinguem entre si
    function dominantColors(data, count) {
        var buckets = {};
        for (var i = 0; i < data.length; i += 4) {
            if (data[i + 3] < 128) continue;
            var key = ((data[i] >> 4) << 8) | ((data[i + 1] >> 4) << 4) | (data[i + 2] >> 4);
            var b = buckets[key];
            if (b) { b.n++; b.r += data[i]; b.g += data[i + 1]; b.b += data[i + 2]; }
            else buckets[key] = { n: 1, r: data[i], g: data[i + 1], b: data[i + 2] };
        }
        var list = [];
        for (var k in buckets) {
            var e = buckets[k];
            list.push({ n: e.n, r: Math.round(e.r / e.n), g: Math.round(e.g / e.n), b: Math.round(e.b / e.n) });
        }
        list.sort(function(a, b) { return b.n - a.n; });
        var out = [];
        for (var j = 0; j < list.length && out.length < count; j++) {
            var c = list[j], far = true;
            for (var m = 0; m < out.length; m++) {
                var d = Math.abs(c.r - out[m].r) + Math.abs(c.g - out[m].g) + Math.abs(c.b - out[m].b);
                if (d < 60) { far = false; break; }
            }
            if (far) out.push(c);
        }
        return out.map(function(c) {
            return "#" + [c.r, c.g, c.b].map(function(v) { return (v < 16 ? "0" : "") + v.toString(16); }).join("");
        });
    }

    signal openRequested(var item)
    signal setWallpaperRequested(string path)
    signal closeRequested()
    signal copyRequested(string text, string message)
    signal createShortcutRequested(string path)

    // Borda vertical esquerda divisória (Nó 560)
    Rectangle {
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        width: 1
        color: KappaTheme.line
    }

    // Lê pixels de uma cópia 48x48 da prévia; nada é gravado nem enviado
    Canvas {
        id: paletteCanvas
        width: 48
        height: 48
        opacity: 0
        x: -100
        property string src: previewImg.status === Image.Ready ? previewImg.source.toString() : ""
        onSrcChanged: {
            root.paletteColors = [];
            if (src !== "") loadImage(src);
        }
        onImageLoaded: requestPaint()
        onPaint: {
            if (src === "" || !isImageLoaded(src)) return;
            var ctx = getContext("2d");
            ctx.clearRect(0, 0, 48, 48);
            ctx.drawImage(src, 0, 0, 48, 48);
            root.paletteColors = root.dominantColors(ctx.getImageData(0, 0, 48, 48).data, 6);
            unloadImage(src);
        }
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 24
        spacing: 16
        opacity: root.isOpen ? 1 : 0
        Behavior on opacity {
            SequentialAnimation {
                PauseAnimation { duration: root.isOpen ? Motion.ms(60) : 0 }
                NumberAnimation { duration: Motion.split; easing.type: Motion.easeEmph }
            }
        }

        // 1. Cabeçalho da Seção PREVIEW (Nó 562: 292x20)
        RowLayout {
            Layout.fillWidth: true
            Layout.preferredHeight: 20
            spacing: 8

            Text {
                textFormat: Text.PlainText
                text: "//"
                font.family: Tokens.mono
                font.pixelSize: 11
                color: KappaTheme.sun
            }

            Text {
                textFormat: Text.PlainText
                text: root.isPt ? "PREVIEW_" : "PREVIEW_"
                font.family: Tokens.ui
                font.pixelSize: 11
                font.bold: true
                color: KappaTheme.inkDim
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

            // Botão fechar painel
            Text {
                textFormat: Text.PlainText
                text: "󰅖"
                font.family: Tokens.mono
                font.pixelSize: 12
                color: KappaTheme.inkDim
                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.closeRequested()
                }
            }
        }

        // 2. Card de Preview Grande (Nó 567: 292x190)
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: 190
            radius: root.effectiveRadius
            color: KappaTheme.paper
            border.width: 1
            border.color: KappaTheme.line
            clip: true

            // Imagem real se for foto (exceto .svg que causa erro de decodificação)
            Image {
                id: previewImg
                anchors.fill: parent
                source: KappaSafe.previewUrl(root.fileItem)
                sourceSize: Qt.size(584, 380)
                cache: false
                fillMode: Image.PreserveAspectCrop
                asynchronous: true
                visible: root.fileItem && root.fileItem.kind === "image" && status === Image.Ready
            }

            // Fallback visual se for pasta ou outro arquivo
            ColumnLayout {
                anchors.centerIn: parent
                spacing: 8
                visible: !previewImg.visible

                Text {
                    textFormat: Text.PlainText
                    Layout.alignment: Qt.AlignHCenter
                    text: {
                        if (!root.fileItem) return "󰈔";
                        if (root.fileItem.is_dir) return "󰉋";
                        switch(root.fileItem.icon_name) {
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
                    font.pixelSize: 56
                    color: (root.fileItem && root.fileItem.is_dir) ? KappaTheme.sun : KappaTheme.inkDim
                }
            }

            // Ticks técnicos de blueprint nos 4 cantos (Nó 570)
            Item {
                anchors.fill: parent
                Rectangle { x: 4; y: 4; width: 6; height: 1; color: KappaTheme.sun }
                Rectangle { x: 4; y: 4; width: 1; height: 6; color: KappaTheme.sun }
                Rectangle { x: parent.width - 10; y: 4; width: 6; height: 1; color: KappaTheme.sun }
                Rectangle { x: parent.width - 5; y: 4; width: 1; height: 6; color: KappaTheme.sun }
                Rectangle { x: 4; y: parent.height - 5; width: 6; height: 1; color: KappaTheme.sun }
                Rectangle { x: 4; y: parent.height - 10; width: 1; height: 6; color: KappaTheme.sun }
                Rectangle { x: parent.width - 10; y: parent.height - 5; width: 6; height: 1; color: KappaTheme.sun }
                Rectangle { x: parent.width - 5; y: parent.height - 10; width: 1; height: 6; color: KappaTheme.sun }
            }

            // Plaqueta de Dimensão / Tamanho no canto inferior direito (Nó 571)
            Rectangle {
                anchors.right: parent.right
                anchors.rightMargin: 8
                anchors.bottom: parent.bottom
                anchors.bottomMargin: 8
                implicitWidth: dimText.implicitWidth + 12
                implicitHeight: 20
                color: Qt.rgba(0, 0, 0, 0.75)
                border.width: 1
                border.color: KappaTheme.line

                Text {
                    textFormat: Text.PlainText
                    id: dimText
                    anchors.centerIn: parent
                    text: root.fileItem ? (root.fileItem.is_dir ? (root.isPt ? "Pasta" : "Folder") : root.fileItem.size_formatted) : ""
                    font.family: Tokens.mono
                    font.pixelSize: 10
                    color: KappaTheme.paper
                }
            }
        }

        // 3. Título e Subtítulo (Nós 573 e 574)
        ColumnLayout {
            Layout.fillWidth: true
            spacing: 2

            Text {
                textFormat: Text.PlainText
                Layout.fillWidth: true
                text: root.fileItem ? root.fileItem.name : ""
                font.family: Tokens.display
                font.pixelSize: 18
                font.bold: true
                color: KappaTheme.ink
                elide: Text.ElideRight
            }

            Text {
                textFormat: Text.PlainText
                Layout.fillWidth: true
                text: {
                    if (!root.fileItem) return "";
                    var k = root.fileItem.kind;
                    var label = k;
                    if (root.fileItem.is_dir) label = root.isPt ? "Diretório" : "Directory";
                    else if (k === "image") label = root.isPt ? "Imagem" : "Image";
                    else if (k === "document") label = root.isPt ? "Documento" : "Document";
                    else if (k === "audio") label = root.isPt ? "Áudio" : "Audio";
                    else if (k === "code") label = root.isPt ? "Código-fonte" : "Source Code";
                    return label + (root.fileItem.is_dir ? "" : (" · " + root.fileItem.size_formatted));
                }
                font.family: Tokens.ui
                font.pixelSize: 12
                color: KappaTheme.inkDim
                elide: Text.ElideRight
            }
        }

        // 4. Seção DETALHES (Nó 575: 292x20)
        RowLayout {
            Layout.fillWidth: true
            Layout.preferredHeight: 20
            spacing: 8

            Text {
                textFormat: Text.PlainText
                text: "//"
                font.family: Tokens.mono
                font.pixelSize: 11
                color: KappaTheme.sun
            }

            Text {
                textFormat: Text.PlainText
                text: root.isPt ? "DETALHES_" : "DETAILS_"
                font.family: Tokens.ui
                font.pixelSize: 11
                font.bold: true
                color: KappaTheme.inkDim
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

        // Tabela de Metadados Chave-Valor (Nós 580 a 597)
        ColumnLayout {
            Layout.fillWidth: true
            spacing: 4

            // TIPO
            RowLayout {
                Layout.fillWidth: true
                height: 22
                Text { textFormat: Text.PlainText; text: root.isPt ? "TIPO" : "TYPE"; font.family: Tokens.mono; font.pixelSize: 11; color: KappaTheme.inkFaint; Layout.preferredWidth: 90 }
                Text { textFormat: Text.PlainText; text: root.fileItem ? root.fileItem.mime_type : "—"; font.family: Tokens.ui; font.pixelSize: 12; color: KappaTheme.ink; Layout.fillWidth: true; elide: Text.ElideRight }
            }

            // MODIFICADO
            RowLayout {
                Layout.fillWidth: true
                height: 22
                Text { textFormat: Text.PlainText; text: root.isPt ? "MODIFICADO" : "MODIFIED"; font.family: Tokens.mono; font.pixelSize: 11; color: KappaTheme.inkFaint; Layout.preferredWidth: 90 }
                Text { textFormat: Text.PlainText; text: root.fileItem ? root.fileItem.modified_formatted : "—"; font.family: Tokens.ui; font.pixelSize: 12; color: KappaTheme.ink; Layout.fillWidth: true; elide: Text.ElideRight }
            }

            // TAMANHO
            RowLayout {
                Layout.fillWidth: true
                Layout.minimumHeight: 22
                Text {
                    textFormat: Text.PlainText
                    text: root.isPt ? "TAMANHO" : "SIZE"
                    font.family: Tokens.mono
                    font.pixelSize: 11
                    color: KappaTheme.inkFaint
                    Layout.preferredWidth: 90
                    Layout.alignment: Qt.AlignTop
                    topPadding: 3
                }

                // Arquivo comum: tamanho direto
                Text {
                    textFormat: Text.PlainText
                    visible: !root.fileItem || !root.fileItem.is_dir
                    text: root.fileItem ? root.fileItem.size_formatted : "—"
                    font.family: Tokens.ui
                    font.pixelSize: 12
                    color: KappaTheme.ink
                    Layout.fillWidth: true
                }

                // Pasta: link Calcular / barra de progresso / resultado
                Item {
                    Layout.fillWidth: true
                    implicitHeight: dirSizeCol.implicitHeight
                    visible: !!(root.fileItem && root.fileItem.is_dir)

                    ColumnLayout {
                        id: dirSizeCol
                        anchors.left: parent.left
                        anchors.right: parent.right
                        spacing: 4

                        // Estado idle: link Calcular
                        Text {
                            textFormat: Text.PlainText
                            visible: root.dirSizePhase === "idle"
                            text: root.isPt ? "Calcular" : "Calculate"
                            font.family: Tokens.ui
                            font.pixelSize: 12
                            font.underline: calcLinkMouse.containsMouse
                            color: KappaTheme.sun

                            MouseArea {
                                id: calcLinkMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.requestDirSize()
                            }
                        }

                        // Estado loading: texto + barra de carregamento igual ao FileList
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 4
                            visible: root.dirSizePhase === "loading"

                            Text {
                                textFormat: Text.PlainText
                                text: root.isPt ? "Calculando…" : "Calculating…"
                                font.family: Tokens.ui
                                font.pixelSize: 12
                                color: KappaTheme.inkDim
                            }

                            Item {
                                id: dirSizeBar
                                Layout.fillWidth: true
                                height: 2
                                clip: true
                                Rectangle { anchors.fill: parent; color: KappaTheme.line }
                                Rectangle {
                                    id: dirSizeSweep
                                    width: parent.width * 0.28
                                    height: parent.height
                                    color: KappaTheme.sun
                                    NumberAnimation on x {
                                        running: root.dirSizePhase === "loading" && !Motion.reduced
                                        loops: Animation.Infinite
                                        from: -dirSizeSweep.width
                                        to: dirSizeBar.width
                                        duration: 900
                                        easing.type: Easing.InOutCubic
                                    }
                                }
                            }
                        }

                        // Estado done: resultado formatado
                        Text {
                            textFormat: Text.PlainText
                            Layout.fillWidth: true
                            visible: root.dirSizePhase === "done"
                            wrapMode: Text.WordWrap
                            text: root.formatDirSizeText(root.dirSizeResult)
                            font.family: Tokens.ui
                            font.pixelSize: 12
                            color: KappaTheme.ink
                        }

                        // Estado empty: backend ainda sem a flag ou erro
                        Text {
                            textFormat: Text.PlainText
                            visible: root.dirSizePhase === "empty"
                            text: "—"
                            font.family: Tokens.ui
                            font.pixelSize: 12
                            color: KappaTheme.inkDim
                        }
                    }
                }
            }

            // LOCAL
            RowLayout {
                Layout.fillWidth: true
                height: 22
                Text { textFormat: Text.PlainText; text: root.isPt ? "LOCAL" : "LOCATION"; font.family: Tokens.mono; font.pixelSize: 11; color: KappaTheme.inkFaint; Layout.preferredWidth: 90 }
                Text {
                    textFormat: Text.PlainText
                    text: root.fileItem ? root.fileItem.path : "—"
                    font.family: Tokens.ui; font.pixelSize: 12
                    color: pathMouse.containsMouse ? KappaTheme.sun : KappaTheme.ink
                    Behavior on color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }
                    Layout.fillWidth: true
                    elide: Text.ElideMiddle
                    MouseArea {
                        id: pathMouse
                        anchors.fill: parent
                        enabled: root.fileItem !== null
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.copyRequested(root.fileItem.path, root.isPt ? "Localização copiada" : "Location copied")
                    }
                }
            }
        }

        // 4b. Seção PERMISSÕES: dono, modo, bits (só o dono altera), SHA-256 e atalho
        ColumnLayout {
            Layout.fillWidth: true
            spacing: 8
            visible: root.fileItem !== null

            RowLayout {
                Layout.fillWidth: true
                Layout.preferredHeight: 20
                spacing: 8

                Text { textFormat: Text.PlainText; text: "//"; font.family: Tokens.mono; font.pixelSize: 11; color: KappaTheme.sun }
                Text {
                    textFormat: Text.PlainText
                    text: root.isPt ? "PERMISSÕES_" : "PERMISSIONS_"
                    font.family: Tokens.ui
                    font.pixelSize: 11
                    font.bold: true
                    color: KappaTheme.inkDim
                }
                Rectangle { Layout.fillWidth: true; height: 1; color: KappaTheme.line }
            }

            // Sem resposta do backend (ou flag ainda ausente): "—"; lendo: texto
            Text {
                textFormat: Text.PlainText
                visible: root.propsData === null
                text: root.propsPhase === "loading" ? (root.isPt ? "Lendo…" : "Reading…") : "—"
                font.family: Tokens.ui
                font.pixelSize: 12
                color: KappaTheme.inkDim
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 4
                visible: root.propsData !== null

                RowLayout {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 22
                    Text { textFormat: Text.PlainText; text: root.isPt ? "DONO" : "OWNER"; font.family: Tokens.mono; font.pixelSize: 11; color: KappaTheme.inkFaint; Layout.preferredWidth: 90 }
                    Text {
                        textFormat: Text.PlainText
                        text: root.propsData ? (root.propsData.owner_name || String(root.propsData.uid)) + ":" + (root.propsData.group_name || String(root.propsData.gid)) : "—"
                        font.family: Tokens.ui
                        font.pixelSize: 12
                        color: KappaTheme.ink
                        Layout.fillWidth: true
                        elide: Text.ElideRight
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 22
                    Text { textFormat: Text.PlainText; text: root.isPt ? "MODO" : "MODE"; font.family: Tokens.mono; font.pixelSize: 11; color: KappaTheme.inkFaint; Layout.preferredWidth: 90 }
                    Text {
                        textFormat: Text.PlainText
                        text: root.propsData ? root.propsData.mode : "—"
                        font.family: Tokens.mono
                        font.pixelSize: 12
                        color: KappaTheme.ink
                        Layout.fillWidth: true
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 22
                    visible: root.propsData !== null && root.propsData.is_symlink === true
                    Text { textFormat: Text.PlainText; text: root.isPt ? "APONTA PARA" : "POINTS TO"; font.family: Tokens.mono; font.pixelSize: 11; color: KappaTheme.inkFaint; Layout.preferredWidth: 90 }
                    Text {
                        id: linkTargetText
                        textFormat: Text.PlainText
                        text: root.propsData && root.propsData.link_target ? root.propsData.link_target : "—"
                        font.family: Tokens.ui
                        font.pixelSize: 12
                        color: linkMouse.containsMouse ? KappaTheme.sun : KappaTheme.ink
                        Layout.fillWidth: true
                        elide: Text.ElideMiddle

                        MouseArea {
                            id: linkMouse
                            anchors.fill: parent
                            hoverEnabled: true
                        }
                        NameTip { text: linkTargetText.text; shown: linkMouse.containsMouse && linkTargetText.truncated }
                    }
                }

                // Grade 3x3: dono/grupo/outros x ler/escrever/executar
                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.topMargin: 4
                    spacing: 4

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 6
                        Item { Layout.preferredWidth: 64; Layout.preferredHeight: 14 }
                        Repeater {
                            model: root.isPt ? ["Ler", "Escrever", "Executar"] : ["Read", "Write", "Execute"]
                            delegate: Text {
                                required property string modelData
                                textFormat: Text.PlainText
                                Layout.fillWidth: true
                                horizontalAlignment: Text.AlignHCenter
                                text: modelData
                                font.family: Tokens.mono
                                font.pixelSize: 10
                                color: KappaTheme.inkFaint
                            }
                        }
                    }

                    Repeater {
                        model: root.isPt ? ["Dono", "Grupo", "Outros"] : ["Owner", "Group", "Others"]
                        delegate: RowLayout {
                            id: permRow
                            required property string modelData
                            required property int index
                            Layout.fillWidth: true
                            spacing: 6

                            Text {
                                textFormat: Text.PlainText
                                text: permRow.modelData
                                font.family: Tokens.ui
                                font.pixelSize: 12
                                color: KappaTheme.ink
                                Layout.preferredWidth: 64
                            }

                            Repeater {
                                model: 3
                                delegate: Rectangle {
                                    id: bitBox
                                    required property int index
                                    readonly property bool isOn: root.permOn(permRow.index, bitBox.index)
                                    Layout.fillWidth: true
                                    implicitHeight: 26
                                    radius: root.effectiveRadius
                                    color: isOn ? KappaTheme.sun : KappaTheme.paper
                                    border.width: 1
                                    border.color: root.canChmod ? KappaTheme.lineStrong : KappaTheme.line
                                    opacity: root.canChmod ? 1 : 0.5
                                    scale: bitMouse.pressed ? Motion.pressScale : 1
                                    Behavior on scale { NumberAnimation { duration: Motion.press; easing.type: Motion.easeOut } }
                                    Behavior on color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }

                                    Text {
                                        textFormat: Text.PlainText
                                        anchors.centerIn: parent
                                        text: ["r", "w", "x"][bitBox.index]
                                        font.family: Tokens.mono
                                        font.pixelSize: 11
                                        font.bold: true
                                        color: bitBox.isOn ? KappaTheme.paper : KappaTheme.inkDim
                                    }

                                    MouseArea {
                                        id: bitMouse
                                        anchors.fill: parent
                                        enabled: root.canChmod
                                        hoverEnabled: true
                                        cursorShape: root.canChmod ? Qt.PointingHandCursor : Qt.ArrowCursor
                                        onClicked: root.toggleBit(permRow.index, bitBox.index)
                                    }
                                }
                            }
                        }
                    }
                }

                Text {
                    textFormat: Text.PlainText
                    visible: root.propsData !== null && !root.canChmod
                    Layout.fillWidth: true
                    wrapMode: Text.WordWrap
                    text: root.propsData && root.propsData.is_symlink
                        ? (root.isPt ? "Links não têm permissão própria" : "Links have no permissions of their own")
                        : (root.isPt ? "Só o dono pode mudar" : "Only the owner can change this")
                    font.family: Tokens.ui
                    font.pixelSize: 11
                    color: KappaTheme.inkDim
                }
            }

            // SHA-256 (só arquivo regular)
            Text {
                textFormat: Text.PlainText
                visible: root.fileItem !== null && !root.fileItem.is_dir && root.shaPhase === "idle"
                text: root.isPt ? "Calcular SHA-256" : "Calculate SHA-256"
                font.family: Tokens.ui
                font.pixelSize: 12
                font.underline: shaLinkMouse.containsMouse
                color: KappaTheme.sun

                MouseArea {
                    id: shaLinkMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.requestSha()
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 4
                visible: root.shaPhase === "loading"

                Text {
                    textFormat: Text.PlainText
                    text: root.isPt ? "Calculando…" : "Calculating…"
                    font.family: Tokens.ui
                    font.pixelSize: 12
                    color: KappaTheme.inkDim
                }

                Item {
                    id: shaBar
                    Layout.fillWidth: true
                    height: 2
                    clip: true
                    Rectangle { anchors.fill: parent; color: KappaTheme.line }
                    Rectangle {
                        id: shaSweep
                        width: shaBar.width * 0.28
                        height: shaBar.height
                        color: KappaTheme.sun
                        NumberAnimation on x {
                            running: root.shaPhase === "loading" && !Motion.reduced
                            loops: Animation.Infinite
                            from: -shaSweep.width
                            to: shaBar.width
                            duration: 900
                            easing.type: Easing.InOutCubic
                        }
                    }
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 6
                visible: root.shaPhase === "done"

                Text {
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    text: root.shaHash
                    wrapMode: Text.WrapAnywhere
                    font.family: Tokens.mono
                    font.pixelSize: 10
                    color: KappaTheme.ink
                }

                Rectangle {
                    implicitWidth: 80
                    implicitHeight: 26
                    radius: root.effectiveRadius
                    color: copyHashMouse.containsMouse ? KappaTheme.tint16 : KappaTheme.paper
                    border.width: 1
                    border.color: KappaTheme.lineStrong
                    Behavior on color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }

                    Text {
                        textFormat: Text.PlainText
                        anchors.centerIn: parent
                        text: root.isPt ? "Copiar" : "Copy"
                        font.family: Tokens.ui
                        font.pixelSize: 12
                        font.bold: true
                        color: KappaTheme.ink
                    }

                    MouseArea {
                        id: copyHashMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.copyRequested(root.shaHash, root.isPt ? "Hash copiado" : "Hash copied")
                    }
                }
            }

            Text {
                textFormat: Text.PlainText
                visible: root.shaPhase === "empty"
                text: "—"
                font.family: Tokens.ui
                font.pixelSize: 12
                color: KappaTheme.inkDim
            }

            // Atalho (link simbólico) na pasta atual; o App escolhe nome e pasta
            Rectangle {
                Layout.fillWidth: true
                implicitHeight: 32
                radius: root.effectiveRadius
                color: shortcutMouse.containsMouse ? KappaTheme.tint16 : KappaTheme.paper
                border.width: 1
                border.color: KappaTheme.lineStrong
                scale: shortcutMouse.pressed ? Motion.pressScale : 1
                Behavior on scale { NumberAnimation { duration: Motion.press; easing.type: Motion.easeOut } }
                Behavior on color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }

                Text {
                    textFormat: Text.PlainText
                    anchors.centerIn: parent
                    text: root.isPt ? "Criar atalho aqui" : "Create shortcut here"
                    font.family: Tokens.ui
                    font.pixelSize: 12
                    font.bold: true
                    color: KappaTheme.ink
                }

                MouseArea {
                    id: shortcutMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        if (root.fileItem) root.createShortcutRequested(root.fileItem.path);
                    }
                }
            }
        }

        // 5. Seção PALETA (Nó 598: se for imagem)
        ColumnLayout {
            Layout.fillWidth: true
            spacing: 8
            visible: root.fileItem && root.fileItem.kind === "image" && root.paletteColors.length > 0

            RowLayout {
                Layout.fillWidth: true
                Layout.preferredHeight: 20
                spacing: 8

                Text { textFormat: Text.PlainText; text: "//"; font.family: Tokens.mono; font.pixelSize: 11; color: KappaTheme.sun }
                Text { textFormat: Text.PlainText; text: root.isPt ? "PALETA_" : "PALETTE_"; font.family: Tokens.ui; font.pixelSize: 11; font.bold: true; color: KappaTheme.inkDim }
                Rectangle {
                    Layout.fillWidth: true
                    height: 1
                    color: KappaTheme.line
                }
            }

            // Amostras: cores dominantes da própria prévia (já limitada por KappaSafe.previewUrl)
            RowLayout {
                Layout.fillWidth: true
                spacing: 6

                Repeater {
                    model: root.paletteColors
                    delegate: Rectangle {
                        required property string modelData
                        Layout.fillWidth: true
                        height: 26
                        radius: root.effectiveRadius
                        color: modelData
                        border.width: 1
                        border.color: swatchMouse.containsMouse ? KappaTheme.sun : KappaTheme.line
                        scale: swatchMouse.pressed ? Motion.pressScale : 1
                        Behavior on scale { NumberAnimation { duration: Motion.press; easing.type: Motion.easeOut } }
                        Behavior on border.color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }
                        MouseArea {
                            id: swatchMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.copyRequested(modelData.toUpperCase(), (root.isPt ? "Cor copiada: " : "Color copied: ") + modelData.toUpperCase())
                        }
                    }
                }
            }
        }

        Item { Layout.fillHeight: true }

        // 6. Barra de Ações (Nó 611: 292x32)
        RowLayout {
            Layout.fillWidth: true
            spacing: 8

            // Botão Abrir
            Rectangle {
                implicitWidth: 70
                implicitHeight: 32
                radius: root.effectiveRadius
                color: openBtnMouse.containsMouse ? KappaTheme.tint16 : KappaTheme.paper
                border.width: 1
                border.color: KappaTheme.lineStrong

                Text {
                    textFormat: Text.PlainText
                    anchors.centerIn: parent
                    text: root.isPt ? "Abrir" : "Open"
                    font.family: Tokens.ui
                    font.pixelSize: 12
                    font.bold: true
                    color: KappaTheme.ink
                }

                scale: openBtnMouse.pressed ? Motion.pressScale : 1
                Behavior on scale { NumberAnimation { duration: Motion.press; easing.type: Motion.easeOut } }
                Behavior on color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }
                Behavior on border.color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }
                MouseArea {
                    id: openBtnMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        if (root.fileItem) root.openRequested(root.fileItem);
                    }
                }
            }

            // Botão Definir como Wallpaper (se for imagem)
            Rectangle {
                Layout.fillWidth: true
                implicitHeight: 32
                radius: root.effectiveRadius
                visible: root.fileItem && root.fileItem.kind === "image"
                color: wallBtnMouse.containsMouse ? KappaTheme.sun : KappaTheme.paper
                border.width: 1
                border.color: KappaTheme.sun

                Text {
                    textFormat: Text.PlainText
                    anchors.centerIn: parent
                    text: root.isPt ? "Definir como wallpaper" : "Set as wallpaper"
                    font.family: Tokens.ui
                    font.pixelSize: 12
                    font.bold: true
                    color: wallBtnMouse.containsMouse ? KappaTheme.paper : KappaTheme.sun
                }

                scale: wallBtnMouse.pressed ? Motion.pressScale : 1
                Behavior on scale { NumberAnimation { duration: Motion.press; easing.type: Motion.easeOut } }
                Behavior on color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }
                Behavior on border.color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }
                MouseArea {
                    id: wallBtnMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        if (root.fileItem) root.setWallpaperRequested(root.fileItem.path);
                    }
                }
            }
        }
    }
}
