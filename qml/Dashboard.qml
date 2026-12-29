import QtQuick
import QtQuick.Layouts
import Quickshell.Io
import "Kappa/Ui/Singletons"

// Painel inicial (viewMode "dash"): estado do sistema e filosofia do Kappa.
// Dados do backend: --dashboard-json (recent, downloads, trash). Sem dados
// (backend antigo ou ok:false) os blocos mostram "—".
Item {
    id: root

    property var devicesList: []
    property var sshList: []
    property var cloudList: []
    property var mtpList: []
    property var pinnedPlaces: []

    readonly property bool isPt: I18n.lang.startsWith("pt")
    readonly property int effectiveRadius: (typeof app !== "undefined" && app && app.systemRadius !== undefined) ? app.systemRadius : Tokens.radius
    readonly property color cyan: "#80d4d9"

    // Entrada: só ao abrir o painel; refresh de dados não repete a animação
    property bool entered: false
    property bool barsShown: false
    onVisibleChanged: {
        if (visible) {
            entered = false;
            barsShown = false;
            root.now = new Date();
            Qt.callLater(function() { root.entered = true; root.barsShown = true; });
        } else {
            entered = false;
            barsShown = false;
        }
    }

    signal deviceClicked(var device)
    signal navigateRequested(string path)
    signal openRequested(var item)
    signal connectedClicked(string kind, var ref)

    // Bytes em base 1024, mesma formatação da Sidebar
    function formatBytes(n) {
        var units = ["B", "KB", "MB", "GB", "TB", "PB"];
        var i = 0;
        var v = n;
        while (v >= 1024 && i < units.length - 1) { v /= 1024; i++; }
        var t = (i === 0 || v >= 100) ? Math.round(v).toString() : v.toFixed(1);
        return (root.isPt ? t.replace(".", ",") : t) + " " + units[i];
    }

    // Ícone por kind, mesmo jeito do FileList (kind = FileKind::as_str)
    function kindIcon(item) {
        if (!item) return "󰈔";
        if (item.is_dir || item.kind === "folder") return "󰉋";
        switch (item.kind) {
            case "document": return "󰈙";
            case "image": return "󰋩";
            case "audio": return "󰎆";
            case "video": return "󰕧";
            case "code": return "󰅩";
            case "archive": return "󰛫";
            default: return "󰈔";
        }
    }

    function kindLabel(kind) {
        var pt = { "image": "IMAGENS_", "video": "VÍDEOS_", "audio": "ÁUDIO_", "document": "DOCUMENTOS_", "code": "CÓDIGO_", "archive": "ARQUIVOS_", "folder": "PASTAS_", "executable": "EXECUTÁVEIS_", "other": "OUTROS_" };
        var en = { "image": "IMAGES_", "video": "VIDEOS_", "audio": "AUDIO_", "document": "DOCUMENTS_", "code": "CODE_", "archive": "ARCHIVES_", "folder": "FOLDERS_", "executable": "EXECUTABLES_", "other": "OTHER_" };
        var m = root.isPt ? pt : en;
        return m[kind] || kind.toUpperCase() + "_";
    }

    function kindColor(kind) {
        switch (kind) {
            case "image": return root.cyan;
            case "video": return KappaTheme.sun;
            case "audio": return KappaTheme.ink;
            case "document": return KappaTheme.inkDim;
            case "code": return Tokens.sunDeep;
            case "archive": return KappaTheme.lineStrong;
            default: return KappaTheme.inkFaint;
        }
    }

    function dash(v) { return (v === undefined || v === null) ? "—" : v; }

    // Discos locais montados com uso (total_bytes), como na Sidebar.
    // Subvolumes do mesmo disco (mesmo total/used) viram um tile só, nomes juntos.
    readonly property var disks: {
        var out = [];
        var byKey = ({});
        for (var i = 0; i < devicesList.length; i++) {
            var d = devicesList[i];
            if (d.is_network) continue;
            if (!d.total_bytes || d.total_bytes <= 0) continue;
            if (d.is_mounted === false) continue;
            var key = d.total_bytes + "_" + (d.used_bytes || 0);
            var g = byKey[key];
            if (!g) {
                g = { label: "", total_bytes: d.total_bytes, used_bytes: d.used_bytes || 0, refs: [] };
                byKey[key] = g;
                out.push(g);
            }
            var nm = d.label || d.name || d.path || "";
            if (nm && g.label.indexOf(nm) < 0) g.label = g.label ? (g.label + " · " + nm) : nm;
            g.refs.push(d);
        }
        return out;
    }

    readonly property var recentShown: recent.slice(0, 8)

    // Chips de conectados: KDE Connect (is_network), MTP, SSH e nuvem
    readonly property var connectedList: {
        var out = [];
        for (var i = 0; i < devicesList.length; i++) {
            var d = devicesList[i];
            if (d.is_network) out.push({ kind: "kde", label: d.label || d.name || "KDE Connect", active: true, ref: d });
        }
        for (var j = 0; j < mtpList.length; j++) {
            var m = mtpList[j];
            out.push({ kind: "mtp", label: m.name || m.model || m.manufacturer || "MTP", active: true, ref: m });
        }
        for (var k = 0; k < sshList.length; k++)
            out.push({ kind: "ssh", label: sshList[k].name, active: sshList[k].mounted === true, ref: sshList[k] });
        for (var n = 0; n < cloudList.length; n++)
            out.push({ kind: "cloud", label: cloudList[n].name, active: cloudList[n].mounted === true, ref: cloudList[n] });
        return out;
    }

    // --- Dados do --dashboard-json ---
    property var dashData: null
    readonly property var recent: (dashData && dashData.recent) ? dashData.recent : []
    readonly property var downloads: (dashData && dashData.ok) ? (dashData.downloads || null) : null
    readonly property var trash: (dashData && dashData.ok) ? (dashData.trash || null) : null
    readonly property int dlToday: {
        if (!downloads || downloads.today === undefined || downloads.today === null) return -1;
        return (typeof downloads.today === "object") ? (downloads.today.count || 0) : downloads.today;
    }
    readonly property var dlSegments: {
        var out = [];
        if (!downloads || !downloads.by_kind) return out;
        var total = 0;
        for (var k in downloads.by_kind) {
            var s = downloads.by_kind[k];
            if (s && s.bytes > 0) { out.push({ kind: k, count: s.count || 0, bytes: s.bytes }); total += s.bytes; }
        }
        out.sort(function(a, b) { return b.bytes - a.bytes; });
        var acc = 0;
        for (var i = 0; i < out.length; i++) {
            out[i].frac = total > 0 ? out[i].bytes / total : 0;
            out[i].start = acc;
            acc += out[i].frac;
        }
        return out;
    }

    function refresh() {
        if (dashProc.running) return;
        dashProc.command = [(typeof app !== "undefined" && app && app.backendBin) ? app.backendBin : "kappa-file-manager", "--dashboard-json"];
        dashProc.running = true;
    }

    Process {
        id: dashProc
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    var parsed = JSON.parse(this.text);
                    if (parsed && parsed.ok) root.dashData = parsed;
                } catch (e) {}
            }
        }
    }

    Timer {
        interval: 30000
        repeat: true
        running: root.visible
        triggeredOnStart: true
        onTriggered: root.refresh()
    }

    // Relógio do cabeçalho: atualiza a cada minuto
    property var now: new Date()
    Timer {
        interval: 60000
        repeat: true
        running: root.visible
        onTriggered: root.now = new Date()
    }
    readonly property string clockText: Qt.formatDateTime(root.now, root.isPt ? "dddd · dd/MM/yyyy · HH:mm" : "dddd · MM/dd/yyyy · HH:mm")

    // Fundo e decorações (mesmo fundo do FileList)
    Rectangle {
        anchors.fill: parent
        color: KappaTheme.paper
        z: -1
    }
    TechCrosses { id: bgCrosses }

    Item {
        anchors.fill: parent
        z: 0

        Text {
            textFormat: Text.PlainText
            anchors.right: parent.right
            anchors.rightMargin: -29
            anchors.bottom: parent.bottom
            anchors.bottomMargin: -120
            text: "蔵"
            font.family: Tokens.jp
            font.pixelSize: 440
            font.bold: true
            color: KappaTheme.ink
            opacity: 0.035
        }
    }

    // Placa mono de um bloco (mesmo estilo da placa do cabeçalho)
    component BlockPlate: Rectangle {
        property string label: ""
        implicitWidth: plateText.implicitWidth + 14
        implicitHeight: 22
        radius: root.effectiveRadius
        color: "transparent"
        border.width: 1
        border.color: KappaTheme.lineStrong

        Text {
            textFormat: Text.PlainText
            id: plateText
            anchors.centerIn: parent
            text: parent.label
            font.family: Tokens.mono
            font.pixelSize: 11
            color: KappaTheme.ink
        }
    }

    // Entrada dos blocos: opacity/y com atraso em cascata (Motion.stagger)
    component BlockIn: Item {
        property int blkIndex: 0
        opacity: root.entered ? 1 : 0
        transform: Translate {
            y: root.entered ? 0 : 8
            Behavior on y {
                SequentialAnimation {
                    PauseAnimation { duration: root.entered ? blkIndex * Motion.stagger : 0 }
                    NumberAnimation { duration: Motion.menu; easing.type: Motion.easeEmph }
                }
            }
        }
        Behavior on opacity {
            SequentialAnimation {
                PauseAnimation { duration: root.entered ? blkIndex * Motion.stagger : 0 }
                NumberAnimation { duration: Motion.menu; easing.type: Motion.easeEmph }
            }
        }
    }

    // Chip genérico de conectado/fixado (altura 28, borda line)
    component DashChip: Rectangle {
        property string chipLabel: ""
        property string chipKanji: ""
        property bool chipActive: false
        property bool chipDot: true
        signal chipClicked()
        implicitWidth: chipRow.implicitWidth + 24
        implicitHeight: 28
        radius: root.effectiveRadius
        color: chipMouse.containsMouse ? KappaTheme.tint5 : "transparent"
        border.width: 1
        border.color: KappaTheme.line
        scale: chipMouse.pressed ? Motion.pressScale : 1
        Behavior on scale { NumberAnimation { duration: Motion.press; easing.type: Motion.easeOut } }
        Behavior on color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }
        Behavior on border.color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }

        RowLayout {
            id: chipRow
            anchors.centerIn: parent
            spacing: 8

            Rectangle {
                visible: chipDot
                width: 6
                height: 6
                radius: 3
                color: chipActive ? root.cyan : KappaTheme.line
            }
            Text {
                textFormat: Text.PlainText
                visible: chipKanji !== ""
                text: chipKanji
                font.family: Tokens.jp
                font.pixelSize: 13
                color: KappaTheme.sun
            }
            Text {
                textFormat: Text.PlainText
                text: chipLabel
                font.family: Tokens.ui
                font.pixelSize: 12
                color: KappaTheme.ink
            }
        }

        MouseArea {
            id: chipMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: parent.chipClicked()
        }
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.leftMargin: 32
        anchors.rightMargin: 32
        anchors.topMargin: 24
        anchors.bottomMargin: 16
        spacing: 24

        // Cabeçalho (~110px): título+Hanko à esquerda, downloads à direita na base
        RowLayout {
            Layout.fillWidth: true
            Layout.preferredHeight: 110
            spacing: 24

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 8

                Rectangle {
                    implicitWidth: dashPlateText.implicitWidth + 14
                    implicitHeight: 22
                    radius: root.effectiveRadius
                    color: "transparent"
                    border.width: 1
                    border.color: KappaTheme.lineStrong

                    Text {
                        textFormat: Text.PlainText
                        id: dashPlateText
                        anchors.centerIn: parent
                        text: root.isPt ? "00 // PAINEL" : "00 // DASHBOARD"
                        font.family: Tokens.mono
                        font.pixelSize: 11
                        color: KappaTheme.ink
                    }
                }

                RowLayout {
                    spacing: 16

                    Text {
                        textFormat: Text.PlainText
                        text: "Kappa"
                        font.family: Tokens.display
                        font.pixelSize: 44
                        font.bold: true
                        color: KappaTheme.ink
                        Layout.alignment: Qt.AlignVCenter
                    }

                    HankoSeal {
                        size: 72
                        Layout.alignment: Qt.AlignVCenter
                    }
                }

                Text {
                    textFormat: Text.PlainText
                    text: root.clockText
                    font.family: Tokens.mono
                    font.pixelSize: 12
                    color: KappaTheme.inkFaint
                }
            }

            // Downloads no cabeçalho: rótulo acima, número 32px, hairlines verticais
            RowLayout {
                Layout.alignment: Qt.AlignBottom
                spacing: 24

                ColumnLayout {
                    spacing: 2
                    Text {
                        textFormat: Text.PlainText
                        text: root.isPt ? "ITENS EM DOWNLOADS" : "IN DOWNLOADS"
                        font.family: Tokens.mono
                        font.pixelSize: 10
                        color: KappaTheme.inkFaint
                    }
                    Text {
                        textFormat: Text.PlainText
                        text: root.downloads ? root.dash(root.downloads.count) : "—"
                        font.family: Tokens.display
                        font.pixelSize: 32
                        font.bold: true
                        color: KappaTheme.ink
                    }
                }

                Rectangle { width: 1; Layout.preferredHeight: 44; color: KappaTheme.line }

                ColumnLayout {
                    spacing: 2
                    Text {
                        textFormat: Text.PlainText
                        text: root.isPt ? "TAMANHO" : "SIZE"
                        font.family: Tokens.mono
                        font.pixelSize: 10
                        color: KappaTheme.inkFaint
                    }
                    Text {
                        textFormat: Text.PlainText
                        text: root.downloads ? root.formatBytes(root.downloads.total_bytes || 0) : "—"
                        font.family: Tokens.display
                        font.pixelSize: 32
                        font.bold: true
                        color: KappaTheme.ink
                    }
                }

                Rectangle { width: 1; Layout.preferredHeight: 44; color: KappaTheme.line }

                ColumnLayout {
                    spacing: 2
                    Text {
                        textFormat: Text.PlainText
                        text: root.isPt ? "HOJE" : "TODAY"
                        font.family: Tokens.mono
                        font.pixelSize: 10
                        color: KappaTheme.inkFaint
                    }
                    Text {
                        textFormat: Text.PlainText
                        text: root.dlToday >= 0 ? root.dlToday : "—"
                        font.family: Tokens.display
                        font.pixelSize: 32
                        font.bold: true
                        color: KappaTheme.ink
                    }
                }
            }
        }

        Flickable {
            id: flick
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            contentWidth: width
            contentHeight: gridCol.implicitHeight
            boundsBehavior: Flickable.StopAtBounds

            ColumnLayout {
                id: gridCol
                x: 0
                y: 0
                width: flick.width
                spacing: 24

                // LINHA 2: discos 7/12 | conectados+lixeira 5/12
                RowLayout {
                    id: row2
                    Layout.fillWidth: true
                    spacing: 24

                    BlockIn {
                        blkIndex: 0
                        Layout.preferredWidth: flick.width * 7 / 12 - 12
                        implicitHeight: disksCol.implicitHeight

                        ColumnLayout {
                            id: disksCol
                            anchors.left: parent.left
                            anchors.right: parent.right
                            spacing: 12

                            BlockPlate { label: root.isPt ? "01 // DISCOS_" : "01 // DISKS_" }

                            Text {
                                textFormat: Text.PlainText
                                visible: root.disks.length === 0
                                text: "—"
                                font.family: Tokens.mono
                                font.pixelSize: 12
                                color: KappaTheme.inkFaint
                            }

                            GridLayout {
                                Layout.fillWidth: true
                                columns: 3
                                columnSpacing: 24
                                rowSpacing: 20

                                Repeater {
                                    model: root.disks

                                    delegate: Rectangle {
                                        id: diskTile
                                        required property var modelData
                                        required property int index
                                        readonly property real frac: diskTile.modelData.total_bytes > 0 ? Math.min(1, (diskTile.modelData.used_bytes || 0) / diskTile.modelData.total_bytes) : 0
                                        Layout.fillWidth: true
                                        implicitHeight: diskTileCol.implicitHeight + 16
                                        radius: root.effectiveRadius
                                        color: diskTileMouse.containsMouse ? KappaTheme.tint5 : "transparent"
                                        scale: diskTileMouse.pressed ? Motion.pressScale : 1
                                        Behavior on scale { NumberAnimation { duration: Motion.press; easing.type: Motion.easeOut } }
                                        Behavior on color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }

                                        ColumnLayout {
                                            id: diskTileCol
                                            anchors.left: parent.left
                                            anchors.right: parent.right
                                            anchors.top: parent.top
                                            anchors.margins: 8
                                            spacing: 4

                                            Text {
                                                textFormat: Text.PlainText
                                                Layout.fillWidth: true
                                                text: diskTile.modelData.label || "—"
                                                font.family: Tokens.ui
                                                font.pixelSize: 13
                                                color: KappaTheme.inkDim
                                                elide: Text.ElideRight
                                            }

                                            Text {
                                                textFormat: Text.PlainText
                                                text: Math.round(diskTile.frac * 100) + "%"
                                                font.family: Tokens.display
                                                font.pixelSize: 40
                                                font.bold: true
                                                color: diskTile.frac >= 0.9 ? KappaTheme.sun : KappaTheme.ink
                                            }

                                            Rectangle {
                                                Layout.fillWidth: true
                                                Layout.preferredHeight: 4
                                                radius: Math.min(2, root.effectiveRadius)
                                                color: KappaTheme.line

                                                Rectangle {
                                                    anchors.left: parent.left
                                                    anchors.top: parent.top
                                                    anchors.bottom: parent.bottom
                                                    width: parent.width * (root.barsShown ? diskTile.frac : 0)
                                                    radius: parent.radius
                                                    color: diskTile.frac >= 0.9 ? KappaTheme.sun : KappaTheme.ink
                                                    Behavior on width {
                                                        SequentialAnimation {
                                                            PauseAnimation { duration: root.barsShown ? diskTile.index * Motion.ms(60) : 0 }
                                                            NumberAnimation { duration: Motion.ms(700); easing.type: Motion.easeEmph }
                                                        }
                                                    }
                                                }
                                            }

                                            Text {
                                                textFormat: Text.PlainText
                                                text: root.formatBytes(diskTile.modelData.used_bytes || 0) + " / " + root.formatBytes(diskTile.modelData.total_bytes || 0)
                                                font.family: Tokens.mono
                                                font.pixelSize: 11
                                                color: KappaTheme.inkFaint
                                            }
                                        }

                                        MouseArea {
                                            id: diskTileMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: root.deviceClicked(diskTile.modelData.refs && diskTile.modelData.refs.length > 0 ? diskTile.modelData.refs[0] : diskTile.modelData)
                                        }
                                    }
                                }
                            }
                        }
                    }

                    ColumnLayout {
                        Layout.preferredWidth: flick.width * 5 / 12 - 12
                        Layout.alignment: Qt.AlignTop
                        spacing: 24

                        BlockIn {
                            blkIndex: 1
                            Layout.fillWidth: true
                            implicitHeight: connectedCol.implicitHeight

                            ColumnLayout {
                                id: connectedCol
                                anchors.left: parent.left
                                anchors.right: parent.right
                                spacing: 12

                                BlockPlate { label: root.isPt ? "04 // CONECTADOS_" : "04 // CONNECTED_" }

                                Text {
                                    textFormat: Text.PlainText
                                    visible: root.connectedList.length === 0
                                    text: root.isPt ? "Nada conectado" : "Nothing connected"
                                    font.family: Tokens.ui
                                    font.pixelSize: 12
                                    color: KappaTheme.inkFaint
                                }

                                Flow {
                                    Layout.fillWidth: true
                                    spacing: 8

                                    Repeater {
                                        model: root.connectedList

                                        delegate: DashChip {
                                            required property var modelData
                                            chipLabel: modelData.label
                                            chipActive: modelData.active
                                            onChipClicked: root.connectedClicked(modelData.kind, modelData.ref)
                                        }
                                    }
                                }
                            }
                        }

                        Rectangle { Layout.fillWidth: true; height: 1; color: KappaTheme.line }

                        BlockIn {
                            blkIndex: 2
                            Layout.fillWidth: true
                            implicitHeight: trashCol.implicitHeight

                            ColumnLayout {
                                id: trashCol
                                anchors.left: parent.left
                                anchors.right: parent.right
                                spacing: 12

                                BlockPlate { label: root.isPt ? "05 // LIXEIRA_" : "05 // TRASH_" }

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 12

                                    Text {
                                        textFormat: Text.PlainText
                                        text: root.trash ? root.dash(root.trash.count) : "—"
                                        font.family: Tokens.display
                                        font.pixelSize: 28
                                        font.bold: true
                                        color: KappaTheme.ink
                                    }
                                    Text {
                                        textFormat: Text.PlainText
                                        text: root.isPt ? "itens" : "items"
                                        font.family: Tokens.ui
                                        font.pixelSize: 13
                                        color: KappaTheme.inkDim
                                    }
                                    Item { Layout.fillWidth: true }
                                    Text {
                                        textFormat: Text.PlainText
                                        text: root.trash ? root.formatBytes(root.trash.total_bytes || 0) : "—"
                                        font.family: Tokens.mono
                                        font.pixelSize: 12
                                        color: KappaTheme.inkFaint
                                    }
                                }
                            }
                        }
                    }
                }

                Rectangle { Layout.fillWidth: true; height: 1; color: KappaTheme.line }

                // LINHA 3: recentes 7/12 | downloads+fixados 5/12
                RowLayout {
                    id: row3
                    Layout.fillWidth: true
                    spacing: 24

                    BlockIn {
                        blkIndex: 3
                        Layout.preferredWidth: flick.width * 7 / 12 - 12
                        Layout.alignment: Qt.AlignTop
                        implicitHeight: recentCol.implicitHeight

                        ColumnLayout {
                            id: recentCol
                            anchors.left: parent.left
                            anchors.right: parent.right
                            spacing: 8

                            BlockPlate { label: root.isPt ? "02 // RECENTES_" : "02 // RECENT_" }

                            Text {
                                textFormat: Text.PlainText
                                visible: root.recentShown.length === 0
                                text: "—"
                                font.family: Tokens.mono
                                font.pixelSize: 12
                                color: KappaTheme.inkFaint
                            }

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: 0

                                Repeater {
                                    model: root.recentShown

                                    delegate: ColumnLayout {
                                        id: recentDelegate
                                        required property var modelData
                                        required property int index
                                        Layout.fillWidth: true
                                        spacing: 0

                                        Rectangle {
                                            Layout.fillWidth: true
                                            Layout.preferredHeight: 32
                                            radius: root.effectiveRadius
                                            color: recentMouse.containsMouse ? KappaTheme.tint5 : "transparent"
                                            scale: recentMouse.pressed ? Motion.pressScale : 1
                                            Behavior on scale { NumberAnimation { duration: Motion.press; easing.type: Motion.easeOut } }
                                            Behavior on color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }

                                            RowLayout {
                                                anchors.fill: parent
                                                anchors.leftMargin: 8
                                                anchors.rightMargin: 8
                                                spacing: 10

                                                Text {
                                                    textFormat: Text.PlainText
                                                    text: root.kindIcon(recentDelegate.modelData)
                                                    font.family: Tokens.mono
                                                    font.pixelSize: 15
                                                    color: (recentDelegate.modelData.is_dir || recentDelegate.modelData.kind === "folder") ? KappaTheme.sun : KappaTheme.inkDim
                                                }

                                                Text {
                                                    textFormat: Text.PlainText
                                                    id: recentName
                                                    Layout.fillWidth: true
                                                    text: recentDelegate.modelData.name || "—"
                                                    font.family: Tokens.ui
                                                    font.pixelSize: 13
                                                    color: KappaTheme.ink
                                                    elide: Text.ElideRight
                                                    NameTip { text: recentDelegate.modelData.name || ""; shown: recentMouse.containsMouse && recentName.truncated }
                                                }

                                                Text {
                                                    textFormat: Text.PlainText
                                                    text: (recentDelegate.modelData.modified_formatted || "—") + " · " + (recentDelegate.modelData.size_formatted || "—")
                                                    font.family: Tokens.mono
                                                    font.pixelSize: 11
                                                    color: KappaTheme.inkFaint
                                                }
                                            }

                                            MouseArea {
                                                id: recentMouse
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                acceptedButtons: Qt.LeftButton
                                                onClicked: root.openRequested(recentDelegate.modelData)
                                            }
                                        }

                                        Rectangle {
                                            Layout.fillWidth: true
                                            height: 1
                                            color: KappaTheme.lineSoft
                                            visible: recentDelegate.index < root.recentShown.length - 1
                                        }
                                    }
                                }
                            }
                        }
                    }

                    ColumnLayout {
                        Layout.preferredWidth: flick.width * 5 / 12 - 12
                        Layout.alignment: Qt.AlignTop
                        spacing: 24

                        BlockIn {
                            blkIndex: 4
                            Layout.fillWidth: true
                            implicitHeight: downloadsCol.implicitHeight

                            ColumnLayout {
                                id: downloadsCol
                                anchors.left: parent.left
                                anchors.right: parent.right
                                spacing: 12

                                BlockPlate { label: "03 // DOWNLOADS_" }

                                Item {
                                    Layout.fillWidth: true
                                    implicitHeight: downloadsBody.implicitHeight

                                    ColumnLayout {
                                        id: downloadsBody
                                        anchors.left: parent.left
                                        anchors.right: parent.right
                                        spacing: 12

                                        Item {
                                            id: ruler
                                            Layout.fillWidth: true
                                            Layout.preferredHeight: 10
                                            visible: root.dlSegments.length > 0

                                            Rectangle {
                                                anchors.fill: parent
                                                radius: 2
                                                color: KappaTheme.line
                                            }

                                            Repeater {
                                                model: root.dlSegments

                                                delegate: Rectangle {
                                                    required property var modelData
                                                    x: modelData.start * ruler.width
                                                    width: Math.max(0, modelData.frac * ruler.width - 1)
                                                    anchors.top: ruler.top
                                                    anchors.bottom: ruler.bottom
                                                    radius: 2
                                                    color: root.kindColor(modelData.kind)
                                                }
                                            }
                                        }

                                        Text {
                                            textFormat: Text.PlainText
                                            visible: root.dlSegments.length === 0
                                            text: "—"
                                            font.family: Tokens.mono
                                            font.pixelSize: 12
                                            color: KappaTheme.inkFaint
                                        }

                                        GridLayout {
                                            Layout.fillWidth: true
                                            columns: 2
                                            columnSpacing: 16
                                            rowSpacing: 6
                                            visible: root.dlSegments.length > 0

                                            Repeater {
                                                model: root.dlSegments

                                                delegate: RowLayout {
                                                    required property var modelData
                                                    Layout.fillWidth: true
                                                    spacing: 8

                                                    Rectangle {
                                                        width: 8
                                                        height: 8
                                                        color: root.kindColor(modelData.kind)
                                                    }
                                                    Text {
                                                        textFormat: Text.PlainText
                                                        Layout.fillWidth: true
                                                        text: root.kindLabel(modelData.kind) + " " + root.formatBytes(modelData.bytes)
                                                        font.family: Tokens.mono
                                                        font.pixelSize: 11
                                                        color: KappaTheme.inkFaint
                                                        elide: Text.ElideRight
                                                    }
                                                }
                                            }
                                        }
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            if (root.downloads && root.downloads.path)
                                                root.navigateRequested(root.downloads.path);
                                        }
                                    }
                                }
                            }
                        }

                        Rectangle { Layout.fillWidth: true; height: 1; color: KappaTheme.line }

                        BlockIn {
                            blkIndex: 5
                            Layout.fillWidth: true
                            implicitHeight: pinsCol.implicitHeight

                            ColumnLayout {
                                id: pinsCol
                                anchors.left: parent.left
                                anchors.right: parent.right
                                spacing: 12

                                BlockPlate { label: root.isPt ? "06 // FIXADOS_" : "06 // PINNED_" }

                                Text {
                                    textFormat: Text.PlainText
                                    visible: root.pinnedPlaces.length === 0
                                    text: "—"
                                    font.family: Tokens.mono
                                    font.pixelSize: 12
                                    color: KappaTheme.inkFaint
                                }

                                Flow {
                                    Layout.fillWidth: true
                                    spacing: 8

                                    Repeater {
                                        model: root.pinnedPlaces

                                        delegate: DashChip {
                                            required property var modelData
                                            chipLabel: modelData.label || modelData.path
                                            chipKanji: modelData.kanji || ""
                                            chipDot: false
                                            onChipClicked: root.navigateRequested(modelData.path)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            Rectangle {
                visible: flick.contentHeight > flick.height
                anchors.right: parent.right
                anchors.rightMargin: 4
                y: flick.y + flick.visibleArea.yPosition * flick.height
                width: 3
                height: flick.visibleArea.heightRatio * flick.height
                radius: Math.min(width / 2, root.effectiveRadius)
                color: KappaTheme.lineStrong
            }
        }

        Rectangle {
            Layout.fillWidth: true
            height: 1
            color: KappaTheme.line
        }

        Text {
            textFormat: Text.PlainText
            Layout.fillWidth: true
            text: root.isPt ? "河 · RUST + QUICKSHELL · 0 HISTÓRICO · 0 TELEMETRIA" : "河 · RUST + QUICKSHELL · 0 HISTORY · 0 TELEMETRY"
            font.family: Tokens.mono
            font.pixelSize: 10
            font.letterSpacing: 2
            color: KappaTheme.inkFaint
        }
    }
}
