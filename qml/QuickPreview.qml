import QtQuick
import QtQuick.Layouts
import QtQuick.Effects
import QtMultimedia
import Quickshell.Io
import "Kappa/Ui/Singletons"

// Prévia rápida estilo Quick Look (Espaço): imagem, texto/código, 1ª página de PDF e áudio.
// Autocontido: recebe `item` + `backendBin`, emite closed/next/previous/openRequested.
// Quem integra (App.qml) mantém a lista visível e troca `item` ao receber next/previous.
Item {
    id: root
    visible: false
    focus: visible

    property var item: null
    property string backendBin: ""

    readonly property bool isPt: I18n.lang.startsWith("pt")
    readonly property int effectiveRadius: (typeof app !== "undefined" && app && app.systemRadius !== undefined) ? app.systemRadius : Tokens.radius
    readonly property var textExts: ["txt", "md", "json", "yaml", "toml", "rs", "qml", "js", "ts", "py", "sh", "c", "h", "cpp", "css", "html", "xml", "log", "ini", "conf"]

    readonly property string ext: item ? KappaSafe.extOf(item.name || "") : ""
    readonly property string previewKind: {
        if (!item || item.is_dir) return "fallback";
        if (ext === "pdf") return "pdf";
        if (KappaSafe.previewUrl(item) !== "") return "image";
        if (item.kind === "audio") return "audio";
        if (item.kind === "code" || (item.kind === "document" && textExts.indexOf(ext) !== -1)) return "text";
        return "fallback";
    }

    signal closed()
    signal next()
    signal previous()
    signal openRequested(var item)

    // Estado do texto (backend --preview-text)
    property string textPhase: "idle" // idle | loading | done | error
    property string textContent: ""
    property bool textTruncated: false
    property bool textBinary: false
    property string textTarget: ""
    readonly property int textLineCount: textContent === "" ? 0 : textContent.split("\n").length
    readonly property string textNumbers: {
        var s = "";
        for (var i = 1; i <= textLineCount; i++) s += i + "\n";
        return s;
    }

    // Estado do PDF (backend --preview-pdf / --preview-clean)
    property string pdfPhase: "idle" // idle | loading | done | error
    property string pdfImageUrl: ""
    property bool pdfMissing: false
    property string pdfTarget: ""
    property bool hadPdfPreview: false

    readonly property bool audioPlaying: player.playbackState === MediaPlayer.PlayingState

    function open(it) {
        root.item = it || null;
        root.visible = true;
        root.forceActiveFocus();
    }

    function requestClose() {
        root.visible = false;
        root.closed();
    }

    function stopAudio() {
        player.stop();
    }

    function runClean() {
        if (!root.hadPdfPreview) return;
        root.hadPdfPreview = false;
        if (!root.backendBin) return;
        cleanProc.command = [root.backendBin, "--preview-clean"];
        cleanProc.running = true;
    }

    function loadForItem() {
        stopAudio();
        player.source = "";
        if (root.previewKind !== "pdf") runClean();
        root.textPhase = "idle";
        root.textContent = "";
        root.textTruncated = false;
        root.textBinary = false;
        root.pdfPhase = "idle";
        root.pdfImageUrl = "";
        root.pdfMissing = false;
        if (!root.item || !root.visible) return;

        if (root.previewKind === "text") {
            if (!root.backendBin) { root.textPhase = "error"; return; }
            root.textPhase = "loading";
            root.textTarget = root.item.path || "";
            if (textProc.running) textProc.running = false;
            textProc.command = [root.backendBin, "--preview-text", root.textTarget];
            textProc.running = true;
        } else if (root.previewKind === "pdf") {
            if (!root.backendBin) { root.pdfPhase = "error"; return; }
            root.pdfPhase = "loading";
            root.pdfTarget = root.item.path || "";
            root.hadPdfPreview = true;
            if (pdfProc.running) pdfProc.running = false;
            pdfProc.command = [root.backendBin, "--preview-pdf", root.pdfTarget];
            pdfProc.running = true;
        } else if (root.previewKind === "audio") {
            player.source = KappaSafe.fileUrl(root.item.path || "");
        }
    }

    function formatTime(ms) {
        var total = Math.max(0, Math.floor(Number(ms || 0) / 1000));
        var m = Math.floor(total / 60);
        var s = total % 60;
        return m + ":" + (s < 10 ? "0" : "") + s;
    }

    function iconFor(it) {
        if (!it) return "󰈔";
        if (it.is_dir) return "󰉋";
        switch (it.kind) {
            case "image": return "󰋩";
            case "audio": return "󰎆";
            case "video": return "󰕧";
            case "code": return "󰅩";
            case "document": return "󰈙";
            case "archive": return "󰛫";
            default: return "󰈔";
        }
    }

    onVisibleChanged: {
        if (root.visible) {
            root.forceActiveFocus();
            root.loadForItem();
        } else {
            root.stopAudio();
            root.runClean();
        }
    }

    onItemChanged: {
        fadeAnim.restart();
        if (root.visible) root.loadForItem();
    }

    Keys.onPressed: function(event) {
        if (event.key === Qt.Key_Escape || event.key === Qt.Key_Space) {
            root.requestClose();
            event.accepted = true;
        } else if (event.key === Qt.Key_Left) {
            root.previous();
            event.accepted = true;
        } else if (event.key === Qt.Key_Right) {
            root.next();
            event.accepted = true;
        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            if (root.item) root.openRequested(root.item);
            event.accepted = true;
        } else {
            event.accepted = true;
        }
    }

    Process {
        id: textProc
        stdout: StdioCollector {
            onStreamFinished: {
                if (!root.item || root.item.path !== root.textTarget) return;
                try {
                    var data = JSON.parse(this.text);
                    if (data.ok && data.binary !== true && typeof data.text === "string") {
                        root.textContent = data.text;
                        root.textTruncated = data.truncated === true;
                        root.textBinary = false;
                        root.textPhase = "done";
                    } else if (data.binary === true) {
                        root.textBinary = true;
                        root.textPhase = "done";
                    } else {
                        root.textPhase = "error";
                    }
                } catch (e) {
                    root.textPhase = "error";
                }
            }
        }
        onExited: function(exitCode) {
            if (root.textPhase === "loading") root.textPhase = "error";
        }
    }

    Process {
        id: pdfProc
        stdout: StdioCollector {
            onStreamFinished: {
                if (!root.item || root.item.path !== root.pdfTarget) return;
                try {
                    var data = JSON.parse(this.text);
                    if (data.ok && data.image) {
                        root.pdfImageUrl = KappaSafe.fileUrl(data.image);
                        root.pdfMissing = false;
                        root.pdfPhase = "done";
                    } else if (data.missing === "pdftoppm") {
                        root.pdfMissing = true;
                        root.pdfPhase = "error";
                    } else {
                        root.pdfPhase = "error";
                    }
                } catch (e) {
                    root.pdfPhase = "error";
                }
            }
        }
        onExited: function(exitCode) {
            if (root.pdfPhase === "loading") root.pdfPhase = "error";
        }
    }

    Process {
        id: cleanProc
    }

    MediaPlayer {
        id: player
        audioOutput: AudioOutput { id: audioOut }
    }

    // Scrim
    Rectangle {
        anchors.fill: parent
        color: Qt.rgba(0, 0, 0, 0.6)
        opacity: root.visible ? 1 : 0
        Behavior on opacity { NumberAnimation { duration: Motion.modal; easing.type: Motion.easeOut } }

        MouseArea {
            anchors.fill: parent
            onClicked: root.requestClose()
        }
    }

    MultiEffect {
        source: dialog
        anchors.fill: dialog
        shadowEnabled: true
        shadowColor: Qt.rgba(0, 0, 0, 0.65)
        shadowVerticalOffset: 14
        shadowBlur: 0.8
    }

    Rectangle {
        id: dialog
        anchors.centerIn: parent
        width: Math.max(280, Math.round(root.width * 0.8))
        height: Math.max(240, Math.round(root.height * 0.8))
        radius: root.effectiveRadius
        color: KappaTheme.paper
        border.width: 1
        border.color: KappaTheme.lineStrong
        clip: true
        opacity: root.visible ? 1 : 0
        scale: root.visible ? 1 : 0.96
        Behavior on opacity { NumberAnimation { duration: Motion.modal; easing.type: Motion.easeOut } }
        Behavior on scale { NumberAnimation { duration: Motion.modal; easing.type: Motion.easeOut } }

        MouseArea { anchors.fill: parent }

        ColumnLayout {
            anchors.fill: parent
            spacing: 0

            // Conteúdo (fade curto a cada troca de item)
            Item {
                id: contentWrap
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true

                NumberAnimation {
                    id: fadeAnim
                    target: contentWrap
                    property: "opacity"
                    from: 0
                    to: 1
                    duration: Motion.hover
                    easing.type: Motion.easeOut
                }

                // Imagem (KappaSafe: só formatos/limite permitidos)
                Image {
                    anchors.fill: parent
                    anchors.margins: 16
                    visible: root.previewKind === "image" && status === Image.Ready
                    fillMode: Image.PreserveAspectFit
                    smooth: true
                    sourceSize.width: Math.max(1, Math.round(dialog.width))
                    sourceSize.height: Math.max(1, Math.round(dialog.height))
                    source: root.previewKind === "image" ? KappaSafe.previewUrl(root.item) : ""
                }

                // PDF: PNG da 1ª página gerado pelo backend
                Image {
                    anchors.fill: parent
                    anchors.margins: 16
                    visible: root.previewKind === "pdf" && root.pdfImageUrl !== "" && status === Image.Ready
                    fillMode: Image.PreserveAspectFit
                    smooth: true
                    sourceSize.width: Math.max(1, Math.round(dialog.width))
                    sourceSize.height: Math.max(1, Math.round(dialog.height))
                    source: root.pdfImageUrl
                }

                // Texto/código rolável com números de linha
                Flickable {
                    anchors.fill: parent
                    visible: root.previewKind === "text" && root.textPhase === "done" && !root.textBinary
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds
                    contentWidth: Math.max(width, codeRow.implicitWidth + 32)
                    contentHeight: Math.max(height, codeRow.implicitHeight + 32)
                    flickableDirection: Flickable.HorizontalAndVerticalFlick

                    Row {
                        id: codeRow
                        x: 16
                        y: 16
                        spacing: 16

                        Text {
                            textFormat: Text.PlainText
                            width: 44
                            horizontalAlignment: Text.AlignRight
                            text: root.textNumbers
                            font.family: Tokens.mono
                            font.pixelSize: 12
                            lineHeight: 1.35
                            color: KappaTheme.inkFaint
                        }
                        Text {
                            textFormat: Text.PlainText
                            text: root.textContent
                            font.family: Tokens.mono
                            font.pixelSize: 12
                            lineHeight: 1.35
                            color: KappaTheme.ink
                        }
                    }
                }

                // Avisos de texto/pdf (binário, erro, carregando, pdftoppm ausente)
                ColumnLayout {
                    anchors.centerIn: parent
                    spacing: 8
                    visible: (root.previewKind === "text" && root.textPhase !== "done")
                             || (root.previewKind === "pdf" && (root.pdfPhase === "loading" || root.pdfPhase === "error" || root.pdfImageUrl === ""))

                    Text {
                        textFormat: Text.PlainText
                        Layout.alignment: Qt.AlignHCenter
                        text: root.previewKind === "pdf"
                              ? (root.pdfPhase === "loading" ? (root.isPt ? "Gerando prévia do PDF…" : "Rendering PDF preview…")
                                 : root.pdfMissing ? (root.isPt ? "Instale o poppler (pdftoppm) para ver PDFs" : "Install poppler (pdftoppm) to preview PDFs")
                                 : (root.isPt ? "Não foi possível gerar a prévia do PDF" : "Could not render the PDF preview"))
                              : (root.textPhase === "loading" ? (root.isPt ? "Carregando…" : "Loading…")
                                 : (root.isPt ? "Não foi possível ler este arquivo" : "Could not read this file"))
                        font.family: Tokens.ui
                        font.pixelSize: 13
                        color: KappaTheme.inkDim
                    }
                }

                Text {
                    anchors.centerIn: parent
                    visible: root.previewKind === "text" && root.textBinary
                    text: root.isPt ? "Arquivo binário — sem prévia de texto" : "Binary file — no text preview"
                    font.family: Tokens.ui
                    font.pixelSize: 13
                    color: KappaTheme.inkDim
                }

                Text {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    anchors.margins: 16
                    visible: root.previewKind === "text" && root.textPhase === "done" && root.textTruncated
                    text: root.isPt ? "… prévia truncada nos primeiros 64 KiB" : "… preview truncated at the first 64 KiB"
                    font.family: Tokens.mono
                    font.pixelSize: 11
                    color: KappaTheme.inkFaint
                }

                // Áudio
                ColumnLayout {
                    anchors.centerIn: parent
                    width: Math.min(parent.width - 64, 480)
                    spacing: 16
                    visible: root.previewKind === "audio"

                    Text {
                        textFormat: Text.PlainText
                        Layout.alignment: Qt.AlignHCenter
                        text: "󰎆"
                        font.family: Tokens.mono
                        font.pixelSize: 56
                        color: KappaTheme.sun
                    }

                    Rectangle {
                        Layout.alignment: Qt.AlignHCenter
                        implicitWidth: 52
                        implicitHeight: 52
                        radius: root.effectiveRadius
                        color: playArea.containsMouse ? KappaTheme.tint10 : "transparent"
                        border.width: 1
                        border.color: KappaTheme.lineStrong
                        scale: playArea.pressed ? Motion.pressScale : 1
                        Behavior on color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }
                        Behavior on scale { NumberAnimation { duration: Motion.press; easing.type: Motion.easeOut } }

                        Text {
                            textFormat: Text.PlainText
                            anchors.centerIn: parent
                            text: root.audioPlaying ? "❚❚" : "▶"
                            font.family: Tokens.mono
                            font.pixelSize: 16
                            color: KappaTheme.sun
                        }
                        MouseArea {
                            id: playArea
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                if (root.audioPlaying) player.pause();
                                else player.play();
                            }
                        }
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: 4
                        radius: 2
                        color: KappaTheme.lineSoft

                        Rectangle {
                            anchors.left: parent.left
                            anchors.top: parent.top
                            anchors.bottom: parent.bottom
                            width: player.duration > 0 ? parent.width * Math.min(1, player.position / player.duration) : 0
                            radius: 2
                            color: KappaTheme.sun
                        }
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: function(mouse) {
                                if (player.duration > 0 && player.seekable)
                                    player.position = player.duration * (mouse.x / width);
                            }
                        }
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        Text {
                            textFormat: Text.PlainText
                            text: root.formatTime(player.position)
                            font.family: Tokens.mono
                            font.pixelSize: 11
                            color: KappaTheme.inkDim
                        }
                        Item { Layout.fillWidth: true }
                        Text {
                            textFormat: Text.PlainText
                            text: root.formatTime(player.duration)
                            font.family: Tokens.mono
                            font.pixelSize: 11
                            color: KappaTheme.inkFaint
                        }
                    }
                }

                // Pasta e outros tipos sem prévia
                ColumnLayout {
                    anchors.centerIn: parent
                    spacing: 10
                    visible: root.previewKind === "fallback"

                    Text {
                        textFormat: Text.PlainText
                        Layout.alignment: Qt.AlignHCenter
                        text: root.iconFor(root.item)
                        font.family: Tokens.mono
                        font.pixelSize: 64
                        color: KappaTheme.sun
                    }
                    Text {
                        textFormat: Text.PlainText
                        Layout.alignment: Qt.AlignHCenter
                        text: root.item ? (root.item.name || "") : ""
                        font.family: Tokens.ui
                        font.pixelSize: 16
                        color: KappaTheme.ink
                    }
                    Text {
                        textFormat: Text.PlainText
                        Layout.alignment: Qt.AlignHCenter
                        text: ((root.item && root.item.size_formatted) || "") + ((root.item && root.item.modified_formatted) ? " · " + root.item.modified_formatted : "")
                        font.family: Tokens.mono
                        font.pixelSize: 11
                        color: KappaTheme.inkDim
                    }
                    Text {
                        textFormat: Text.PlainText
                        Layout.alignment: Qt.AlignHCenter
                        text: root.isPt ? "Sem prévia para este tipo" : "No preview for this type"
                        font.family: Tokens.ui
                        font.pixelSize: 13
                        color: KappaTheme.inkFaint
                    }
                }

                // Fechar (canto superior direito do cartão)
                Rectangle {
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.margins: 12
                    implicitWidth: 30
                    implicitHeight: 30
                    radius: root.effectiveRadius
                    color: closeArea.containsMouse ? KappaTheme.tint10 : "transparent"
                    border.width: 1
                    border.color: KappaTheme.line

                    Text {
                        textFormat: Text.PlainText
                        anchors.centerIn: parent
                        text: "✕"
                        font.family: Tokens.ui
                        font.pixelSize: 12
                        color: KappaTheme.inkDim
                    }
                    MouseArea {
                        id: closeArea
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.requestClose()
                    }
                }
            }

            Rectangle {
                Layout.fillWidth: true
                implicitHeight: 1
                color: KappaTheme.line
            }

            // Rodapé: nome · tamanho/data, dicas de teclado
            RowLayout {
                Layout.fillWidth: true
                Layout.margins: 16
                spacing: 16

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 2

                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        text: root.item ? (root.item.name || "") : ""
                        elide: Text.ElideRight
                        font.family: Tokens.ui
                        font.pixelSize: 14
                        color: KappaTheme.ink
                    }
                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        text: ((root.item && root.item.size_formatted) || "") + ((root.item && root.item.modified_formatted) ? " · " + root.item.modified_formatted : "")
                        elide: Text.ElideRight
                        font.family: Tokens.mono
                        font.pixelSize: 11
                        color: KappaTheme.inkDim
                    }
                }

                Text {
                    textFormat: Text.PlainText
                    text: root.isPt ? "Espaço fechar · ←/→ navegar · Enter abrir" : "Space close · ←/→ navigate · Enter open"
                    font.family: Tokens.mono
                    font.pixelSize: 10
                    color: KappaTheme.inkFaint
                }
            }
        }
    }
}
