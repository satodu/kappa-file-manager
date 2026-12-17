import QtQuick
import QtQuick.Layouts
import QtQuick.Shapes
import "Kappa/Ui/Singletons"
import "KindTable.js" as KindTable

// Navegação de celular em modo MTP (somente leitura). Visual igual ao FileList (lista e grade):
// mesmo cabeçalho de colunas, linhas de 48px, tiles 168x176, hairlines, cores e raios.
// O caminho, a troca Lista/Grade e a ordenação vêm da Toolbar e do App; dados vêm de --mtp-browse.
Item {
    id: root

    property var items: []
    property string status: ""
    property bool gridMode: false
    property string sortField: "name"
    property string sortDirection: "asc"
    property real systemRadius: Tokens.radius
    property bool isPt: true
    property var nameMatcher: function(name) { return true; }
    property string category: "all"
    property var categoryOf: function(item) { return "other"; }
    readonly property int effectiveRadius: systemRadius
    // Storages (primeira tela) viram cartões; pastas e arquivos seguem a lista/grade
    readonly property bool storageMode: items.length > 0 && items[0].storage === true
    readonly property var rows: sortRows(filterRows(items, nameMatcher, category), sortField, sortDirection)
    readonly property string shownStatus: status !== "" ? status : ((rows.length === 0 && items.length > 0) ? (isPt ? "Nenhum resultado" : "No results") : "")
    readonly property bool isBusyStatus: status === (isPt ? "Carregando…" : "Loading…") || status === (isPt ? "Tentando de novo…" : "Retrying…")
    readonly property bool canRetryStatus: items.length === 0 && status !== "" && !isBusyStatus && status !== (isPt ? "Vazio" : "Empty")

    // Seleção (nomes na pasta atual): o App é dono do estado; aqui só se pede a mudança por sinal
    property var selectedNames: []
    property bool canPaste: false
    property bool canSendToPane: false
    // Cabeçalho do aparelho na primeira tela
    property string deviceTitle: ""
    property string deviceMeta: ""
    property bool connected: true
    property string anchorName: ""
    readonly property var selectedSet: {
        var set = {};
        for (var i = 0; i < selectedNames.length; i++) set[selectedNames[i]] = true;
        return set;
    }

    signal openItem(var item)
    signal sortHeaderClicked(string field)
    signal selectionRequested(var names)
    signal copyRequested()
    signal cutRequested()
    signal pasteRequested()
    signal sendToPaneRequested(string mode)
    signal deleteRequested()
    signal renameRequested()
    signal newFolderRequested()
    signal openSelectedRequested()
    signal rowsReported(var names)
    signal refreshRequested()
    signal quickOpenRequested(var storage, var names)

    onItemsChanged: anchorName = ""
    // O App precisa da ordem mostrada (filtro + ordenação) para navegar com as setas
    function reportRows() { if (visible) rowsReported(rows.map(function(r) { return r.name; })); }
    onRowsChanged: reportRows()
    onVisibleChanged: reportRows()

    function indexOfRow(name) {
        for (var i = 0; i < rows.length; i++) if (rows[i].name === name) return i;
        return -1;
    }

    // Clique: simples seleciona um, Ctrl alterna, Shift seleciona o intervalo desde a âncora
    function pick(item, modifiers) {
        if (item.storage) return;
        var names = [];
        var idx = indexOfRow(item.name);
        if ((modifiers & Qt.ShiftModifier) && anchorName !== "" && indexOfRow(anchorName) >= 0) {
            var a = indexOfRow(anchorName);
            for (var i = Math.min(a, idx); i <= Math.max(a, idx); i++) names.push(rows[i].name);
        } else if (modifiers & Qt.ControlModifier) {
            names = selectedNames.slice();
            var at = names.indexOf(item.name);
            if (at >= 0) names.splice(at, 1); else names.push(item.name);
            anchorName = item.name;
        } else {
            names = [item.name];
            anchorName = item.name;
        }
        selectionRequested(names);
    }

    // Menu de contexto (mesma pele do menu do Kappa): em cima de um item ou no fundo da pasta
    function showMenu(item, px, py) {
        if (item && !item.storage && selectedSet[item.name] !== true) selectionRequested([item.name]);
        menu.onItem = !!item && !item.storage;
        menu.x = Math.max(8, Math.min(px, root.width - menu.width - 8));
        menu.y = Math.max(8, Math.min(py, root.height - menu.implicitHeight - 8));
        menu.open = true;
    }

    // Filtro da busca: nome (mesmas regras do Kappa) e categoria dos chips
    function filterRows(list, matcher, cat) {
        var out = [];
        var src = list || [];
        for (var i = 0; i < src.length; i++) {
            var it = src[i];
            if (it.storage) { out.push(it); continue; }
            if (!matcher(it.name)) continue;
            if (cat !== "all" && categoryOf(it) !== cat) continue;
            out.push(it);
        }
        return out;
    }

    function extensionOf(name) {
        var i = name.lastIndexOf(".");
        return i > 0 ? name.substring(i + 1).toLowerCase() : "";
    }

    // Pastas primeiro; depois o campo escolhido na Toolbar (nome, tipo, data ou tamanho)
    function sortRows(list, field, direction) {
        var copy = (list || []).slice();
        var sign = direction === "desc" ? -1 : 1;
        copy.sort(function(a, b) {
            if (a.is_folder !== b.is_folder) return a.is_folder ? -1 : 1;
            var r = 0;
            if (field === "size") r = (a.size || 0) - (b.size || 0);
            else if (field === "modified") r = (a.modified || 0) - (b.modified || 0);
            else if (field === "type") r = extensionOf(a.name).localeCompare(extensionOf(b.name));
            if (r === 0) r = a.name.toLowerCase().localeCompare(b.name.toLowerCase());
            return r * sign;
        });
        return copy;
    }

    function formatSize(bytes) {
        if (bytes === undefined || bytes === null || bytes <= 0) return "—";
        var units = ["B", "KB", "MB", "GB", "TB"];
        var v = bytes, i = 0;
        while (v >= 1024 && i < units.length - 1) { v /= 1024; i++; }
        return (i === 0 ? v.toFixed(0) : v.toFixed(1).replace(".", ",")) + " " + units[i];
    }

    function formatDate(seconds) {
        if (!seconds || seconds <= 0) return "—";
        return new Date(seconds * 1000).toLocaleDateString(Qt.locale(), Locale.ShortFormat);
    }

    // Mesmos glifos do FileList, escolhidos pela categoria da extensão
    function glyphFor(item) {
        if (item.is_folder) return "󰉋";
        switch (KindTable.kindOf(item.name)) {
            case "audio": return "󰎆";
            case "video": return "󰕧";
            case "image": return "󰋩";
            case "archive": return "󰛫";
            case "code": return "󰅩";
            case "doc": return "󰈙";
            default: return "󰈔";
        }
    }

    function sizeText(item) {
        if (item.storage) return formatSize(item.size) + (isPt ? " livre" : " free");
        return formatSize(item.size);
    }

    function typeText(item) {
        if (item.storage) return isPt ? "Armazenamento" : "Storage";
        if (item.is_folder) return isPt ? "Pasta" : "Folder";
        var e = extensionOf(item.name);
        return e === "" ? (isPt ? "Arquivo" : "File") : e.toUpperCase();
    }

    // Cabeçalho de colunas (só na lista): 32px, rótulos 11px em inkFaint
    Rectangle {
        id: colHeader
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        height: (root.gridMode || root.storageMode) ? 0 : 32
        visible: !root.gridMode && !root.storageMode
        color: KappaTheme.paper

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: 20
            anchors.rightMargin: 20
            spacing: 0

            Text {
                Layout.fillWidth: true
                textFormat: Text.PlainText
                text: (root.isPt ? "NOME" : "NAME") + (root.sortField === "name" ? (root.sortDirection === "asc" ? " ↑" : " ↓") : "")
                font.family: Tokens.ui
                font.pixelSize: 11
                font.bold: root.sortField === "name"
                color: root.sortField === "name" ? KappaTheme.sun : KappaTheme.inkFaint

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.sortHeaderClicked("name")
                }
            }
            Text {
                Layout.preferredWidth: 150
                textFormat: Text.PlainText
                text: (root.isPt ? "TIPO" : "TYPE") + (root.sortField === "type" ? (root.sortDirection === "asc" ? " ↑" : " ↓") : "")
                font.family: Tokens.ui
                font.pixelSize: 11
                font.bold: root.sortField === "type"
                color: root.sortField === "type" ? KappaTheme.sun : KappaTheme.inkFaint

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.sortHeaderClicked("type")
                }
            }
            Text {
                Layout.preferredWidth: 160
                textFormat: Text.PlainText
                text: (root.isPt ? "MODIFICADO" : "MODIFIED") + (root.sortField === "modified" ? (root.sortDirection === "asc" ? " ↑" : " ↓") : "")
                font.family: Tokens.ui
                font.pixelSize: 11
                font.bold: root.sortField === "modified"
                color: root.sortField === "modified" ? KappaTheme.sun : KappaTheme.inkFaint

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.sortHeaderClicked("modified")
                }
            }
            Text {
                Layout.preferredWidth: 100
                textFormat: Text.PlainText
                text: (root.isPt ? "TAMANHO" : "SIZE") + (root.sortField === "size" ? (root.sortDirection === "asc" ? " ↑" : " ↓") : "")
                font.family: Tokens.ui
                font.pixelSize: 11
                font.bold: root.sortField === "size"
                color: root.sortField === "size" ? KappaTheme.sun : KappaTheme.inkFaint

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
    }

    // Estado: carregando, erro ou pasta vazia
    Column {
        z: 2
        anchors.top: colHeader.bottom
        anchors.topMargin: 20
        anchors.horizontalCenter: parent.horizontalCenter
        spacing: 12
        visible: root.shownStatus !== ""

        Text {
            anchors.horizontalCenter: parent.horizontalCenter
            textFormat: Text.PlainText
            text: root.shownStatus
            wrapMode: Text.WordWrap
            width: Math.min(root.width - 40, 520)
            horizontalAlignment: Text.AlignHCenter
            font.family: Tokens.ui
            font.pixelSize: 13
            color: KappaTheme.inkDim
        }

        Rectangle {
            visible: root.canRetryStatus
            anchors.horizontalCenter: parent.horizontalCenter
            implicitWidth: retryLabel.implicitWidth + 24
            implicitHeight: 30
            radius: Math.min(root.effectiveRadius, 6)
            color: retryStatusMouse.containsMouse ? KappaTheme.tint10 : KappaTheme.paperLift
            border.width: 1
            border.color: retryStatusMouse.containsMouse ? KappaTheme.lineStrong : KappaTheme.line

            Text {
                id: retryLabel
                anchors.centerIn: parent
                textFormat: Text.PlainText
                text: root.isPt ? "↻  Tentar novamente" : "↻  Try again"
                font.family: Tokens.ui
                font.pixelSize: 12
                color: KappaTheme.ink
            }

            MouseArea {
                id: retryStatusMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.refreshRequested()
            }
        }
    }

    // Lista
    ListView {
        id: list
        visible: !root.gridMode && !root.storageMode
        anchors.top: colHeader.bottom
        anchors.bottom: parent.bottom
        anchors.left: parent.left
        anchors.right: parent.right
        clip: true
        model: root.rows

        delegate: Rectangle {
            required property var modelData
            width: list.width
            height: 48
            radius: Math.min(root.effectiveRadius, 4)
            readonly property bool isSelected: root.selectedSet[modelData.name] === true
            color: isSelected ? KappaTheme.tint10 : (rowMouse.containsMouse ? KappaTheme.tint5 : "transparent")

            // Marcador de seleção: barra de 2px na lateral (igual ao FileList)
            Rectangle {
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                width: 2
                height: parent.height - 16
                radius: 1
                color: KappaTheme.sun
                visible: isSelected
            }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 20
                anchors.rightMargin: 20
                spacing: 0

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 12

                    Text {
                        textFormat: Text.PlainText
                        text: root.glyphFor(modelData)
                        font.family: Tokens.mono
                        font.pixelSize: 16
                        color: modelData.is_folder ? KappaTheme.sun : KappaTheme.inkDim
                    }

                    Text {
                        Layout.fillWidth: true
                        textFormat: Text.PlainText
                        text: modelData.name
                        elide: Text.ElideRight
                        font.family: Tokens.ui
                        font.pixelSize: 13
                        font.bold: modelData.is_folder === true
                        color: (isSelected || modelData.is_folder) ? KappaTheme.ink : KappaTheme.inkDim
                    }
                }

                Text {
                    Layout.preferredWidth: 150
                    textFormat: Text.PlainText
                    text: root.typeText(modelData)
                    elide: Text.ElideRight
                    font.family: Tokens.ui
                    font.pixelSize: 12
                    color: isSelected ? KappaTheme.ink : KappaTheme.inkDim
                }

                Text {
                    Layout.preferredWidth: 160
                    textFormat: Text.PlainText
                    text: root.formatDate(modelData.modified)
                    font.family: Tokens.ui
                    font.pixelSize: 12
                    color: KappaTheme.inkFaint
                }

                Text {
                    Layout.preferredWidth: 100
                    textFormat: Text.PlainText
                    text: root.sizeText(modelData)
                    font.family: Tokens.mono
                    font.pixelSize: 12
                    color: KappaTheme.inkFaint
                }
            }

            MouseArea {
                id: rowMouse
                anchors.fill: parent
                hoverEnabled: true
                acceptedButtons: Qt.LeftButton | Qt.RightButton
                onClicked: function(mouse) {
                    if (mouse.button === Qt.RightButton) {
                        var p = rowMouse.mapToItem(root, mouse.x, mouse.y);
                        root.showMenu(modelData, p.x, p.y);
                    } else {
                        root.pick(modelData, mouse.modifiers);
                    }
                }
                onDoubleClicked: function(mouse) {
                    if (mouse.button === Qt.LeftButton) root.openItem(modelData);
                }
            }
        }
    }

    // Grade: margens de 24px, células 184x196, tile 168x176 (Frame 759)
    GridView {
        id: grid
        visible: root.gridMode && !root.storageMode
        anchors.fill: parent
        anchors.margins: 24
        clip: true
        cellWidth: 184
        cellHeight: 196
        model: root.rows

        delegate: Item {
            required property var modelData
            width: grid.cellWidth
            height: grid.cellHeight

            Rectangle {
                id: tile
                width: 168
                height: 176
                radius: root.effectiveRadius
                readonly property bool isSelected: root.selectedSet[modelData.name] === true
                color: isSelected ? KappaTheme.tint10 : (tileMouse.containsMouse ? KappaTheme.tint10 : KappaTheme.tint5)
                border.width: 1
                border.color: isSelected ? KappaTheme.sun : (tileMouse.containsMouse ? KappaTheme.lineStrong : KappaTheme.line)

                // Ticks de canto na seleção (Nó 919): cada canto é um arco que acompanha o raio do card
                Shape {
                    id: cornerTicks
                    anchors.fill: parent
                    visible: tile.isSelected
                    preferredRendererType: Shape.CurveRenderer
                    readonly property real o: 0.5
                    readonly property real r: Math.max(0, Math.min(tile.radius, 30) - 0.5)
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

                    Rectangle {
                        Layout.preferredWidth: 152
                        Layout.preferredHeight: 100
                        radius: root.effectiveRadius
                        color: KappaTheme.paperLift
                        border.width: 1
                        border.color: KappaTheme.lineSoft

                        Text {
                            anchors.centerIn: parent
                            textFormat: Text.PlainText
                            text: root.glyphFor(modelData)
                            font.family: Tokens.mono
                            font.pixelSize: 44
                            color: modelData.is_folder ? KappaTheme.sun : KappaTheme.inkDim
                        }
                    }

                    Text {
                        Layout.fillWidth: true
                        textFormat: Text.PlainText
                        text: modelData.name
                        elide: Text.ElideRight
                        font.family: Tokens.ui
                        font.pixelSize: 13
                        font.bold: modelData.is_folder === true
                        color: KappaTheme.ink
                    }

                    Text {
                        Layout.fillWidth: true
                        textFormat: Text.PlainText
                        text: root.formatDate(modelData.modified) + " · " + root.sizeText(modelData)
                        elide: Text.ElideRight
                        font.family: Tokens.mono
                        font.pixelSize: 11
                        color: KappaTheme.inkFaint
                    }
                }

                MouseArea {
                    id: tileMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                    onClicked: function(mouse) {
                        if (mouse.button === Qt.RightButton) {
                            var p = tileMouse.mapToItem(root, mouse.x, mouse.y);
                            root.showMenu(modelData, p.x, p.y);
                        } else {
                            root.pick(modelData, mouse.modifiers);
                        }
                    }
                    onDoubleClicked: function(mouse) {
                        if (mouse.button === Qt.LeftButton) root.openItem(modelData);
                    }
                }
            }
        }
    }

    // Primeira tela: cabeçalho do aparelho + um cartão por armazenamento (uso, livre, total e atalhos)
    ListView {
        id: storageList
        visible: root.storageMode
        anchors.fill: parent
        anchors.margins: 24
        spacing: 16
        clip: true
        model: root.storageMode ? root.items : []

        header: Item {
            width: storageList.width
            height: 112

            Rectangle {
                id: deviceCard
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                height: 96
                radius: root.effectiveRadius
                color: KappaTheme.paperLift
                border.width: 1
                border.color: KappaTheme.line

                // Selo do aparelho
                Rectangle {
                    id: seal
                    anchors.left: parent.left
                    anchors.leftMargin: 20
                    anchors.verticalCenter: parent.verticalCenter
                    width: 56
                    height: 56
                    radius: 28
                    color: "transparent"
                    border.width: 1
                    border.color: KappaTheme.sun

                    Text {
                        anchors.centerIn: parent
                        textFormat: Text.PlainText
                        text: "󰕓"
                        font.family: Tokens.mono
                        font.pixelSize: 24
                        color: KappaTheme.sun
                    }
                }

                ColumnLayout {
                    anchors.left: seal.right
                    anchors.leftMargin: 16
                    anchors.right: headerActions.left
                    anchors.rightMargin: 16
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 4

                    Text {
                        Layout.fillWidth: true
                        textFormat: Text.PlainText
                        text: root.deviceTitle
                        elide: Text.ElideRight
                        font.family: Tokens.display
                        font.pixelSize: 22
                        font.bold: true
                        color: KappaTheme.ink
                    }
                    Text {
                        Layout.fillWidth: true
                        textFormat: Text.PlainText
                        text: root.deviceMeta
                        elide: Text.ElideRight
                        font.family: Tokens.mono
                        font.pixelSize: 11
                        color: KappaTheme.inkFaint
                    }
                }

                RowLayout {
                    id: headerActions
                    anchors.right: parent.right
                    anchors.rightMargin: 20
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 8

                    // Plaqueta de estado
                    Rectangle {
                        Layout.preferredHeight: 22
                        Layout.preferredWidth: stateRow.implicitWidth + 20
                        radius: Math.min(root.effectiveRadius, 4)
                        color: "transparent"
                        border.width: 1
                        border.color: root.connected ? KappaTheme.sun : KappaTheme.lineStrong

                        Row {
                            id: stateRow
                            anchors.centerIn: parent
                            spacing: 6
                            Rectangle {
                                anchors.verticalCenter: parent.verticalCenter
                                width: 6
                                height: 6
                                radius: 3
                                color: root.connected ? KappaTheme.sun : KappaTheme.inkFaint
                            }
                            Text {
                                textFormat: Text.PlainText
                                text: "MTP · " + (root.connected ? (root.isPt ? "CONECTADO" : "CONNECTED") : (root.isPt ? "DESCONECTADO" : "DISCONNECTED"))
                                font.family: Tokens.mono
                                font.pixelSize: 10
                                color: root.connected ? KappaTheme.ink : KappaTheme.inkFaint
                            }
                        }
                    }

                    // Atualizar
                    Rectangle {
                        Layout.preferredHeight: 28
                        Layout.preferredWidth: 28
                        radius: Math.min(root.effectiveRadius, 6)
                        color: refreshMouse.containsMouse ? KappaTheme.tint10 : "transparent"
                        border.width: 1
                        border.color: KappaTheme.line

                        Text {
                            anchors.centerIn: parent
                            textFormat: Text.PlainText
                            text: "↻"
                            font.family: Tokens.ui
                            font.pixelSize: 15
                            color: KappaTheme.inkDim
                        }
                        MouseArea {
                            id: refreshMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.refreshRequested()
                        }
                    }
                }
            }
        }

        delegate: Rectangle {
            id: card
            required property var modelData
            readonly property real total: modelData.capacity || 0
            readonly property real free: modelData.free || 0
            readonly property real used: Math.max(0, total - free)
            readonly property real fraction: total > 0 ? Math.min(1, used / total) : 0
            readonly property bool internal: /intern|interno|internal/i.test(modelData.name || "")
            readonly property color accent: fraction >= 0.9 ? KappaTheme.sun : KappaTheme.ink
            width: storageList.width
            height: 176
            radius: root.effectiveRadius
            color: storageMouse.containsMouse ? KappaTheme.tint5 : KappaTheme.paperLift
            border.width: 1
            border.color: storageMouse.containsMouse ? KappaTheme.lineStrong : KappaTheme.line

            MouseArea {
                id: storageMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.openItem(modelData)
            }

            ColumnLayout {
                anchors.fill: parent
                anchors.margins: 20
                spacing: 10

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 12

                    Rectangle {
                        Layout.preferredWidth: 36
                        Layout.preferredHeight: 36
                        radius: Math.min(root.effectiveRadius, 8)
                        color: KappaTheme.tint5
                        border.width: 1
                        border.color: KappaTheme.line
                        Text {
                            anchors.centerIn: parent
                            textFormat: Text.PlainText
                            text: card.internal ? "󰋊" : "󰍛"
                            font.family: Tokens.mono
                            font.pixelSize: 18
                            color: KappaTheme.sun
                        }
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 2
                        Text {
                            Layout.fillWidth: true
                            textFormat: Text.PlainText
                            text: modelData.name
                            elide: Text.ElideRight
                            font.family: Tokens.ui
                            font.pixelSize: 15
                            font.bold: true
                            color: KappaTheme.ink
                        }
                        Text {
                            textFormat: Text.PlainText
                            text: card.internal ? (root.isPt ? "ARMAZENAMENTO INTERNO" : "INTERNAL STORAGE") : (root.isPt ? "CARTÃO / ARMAZENAMENTO EXTERNO" : "CARD / EXTERNAL STORAGE")
                            font.family: Tokens.mono
                            font.pixelSize: 10
                            color: KappaTheme.inkFaint
                        }
                    }

                    ColumnLayout {
                        spacing: 0
                        Text {
                            Layout.alignment: Qt.AlignRight
                            textFormat: Text.PlainText
                            text: Math.round(card.fraction * 100) + "%"
                            font.family: Tokens.display
                            font.pixelSize: 24
                            font.bold: true
                            color: card.accent
                        }
                        Text {
                            Layout.alignment: Qt.AlignRight
                            textFormat: Text.PlainText
                            text: root.isPt ? "EM USO" : "IN USE"
                            font.family: Tokens.mono
                            font.pixelSize: 9
                            color: KappaTheme.inkFaint
                        }
                    }
                }

                // Barra de uso segmentada (25% por marca); vermillion a partir de 90%
                Item {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 8

                    Rectangle {
                        anchors.fill: parent
                        radius: 2
                        color: KappaTheme.lineSoft
                    }
                    Rectangle {
                        width: parent.width * card.fraction
                        height: parent.height
                        radius: 2
                        color: card.fraction >= 0.9 ? KappaTheme.sun : KappaTheme.inkDim
                    }
                    Repeater {
                        model: 3
                        Rectangle {
                            required property int index
                            x: parent.width * (index + 1) / 4
                            width: 1
                            height: parent.height
                            color: KappaTheme.paperLift
                        }
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 24
                    Text {
                        textFormat: Text.PlainText
                        text: (root.isPt ? "USADO " : "USED ") + root.formatSize(card.used)
                        font.family: Tokens.mono
                        font.pixelSize: 12
                        color: KappaTheme.inkDim
                    }
                    Text {
                        textFormat: Text.PlainText
                        text: (root.isPt ? "LIVRE " : "FREE ") + root.formatSize(card.free)
                        font.family: Tokens.mono
                        font.pixelSize: 12
                        font.bold: true
                        color: KappaTheme.ink
                    }
                    Text {
                        Layout.fillWidth: true
                        horizontalAlignment: Text.AlignRight
                        textFormat: Text.PlainText
                        text: "TOTAL " + root.formatSize(card.total)
                        font.family: Tokens.mono
                        font.pixelSize: 12
                        color: KappaTheme.inkFaint
                    }
                }

                // Atalhos para as pastas padrão do Android (se a pasta não existir, a tela mostra o aviso)
                Flow {
                    Layout.fillWidth: true
                    spacing: 8

                    Repeater {
                        model: [
                            { name: "Download", label: root.isPt ? "Downloads" : "Downloads" },
                            { name: "DCIM", label: root.isPt ? "Câmera" : "Camera" },
                            { name: "Pictures", label: root.isPt ? "Imagens" : "Pictures" },
                            { name: "Music", label: root.isPt ? "Música" : "Music" },
                            { name: "Documents", label: root.isPt ? "Documentos" : "Documents" },
                            { name: "Movies", label: root.isPt ? "Vídeos" : "Movies" }
                        ]

                        Rectangle {
                            required property var modelData
                            width: chipLabel.implicitWidth + 20
                            height: 26
                            radius: Math.min(root.effectiveRadius, 6)
                            color: chipMouse.containsMouse ? KappaTheme.tint10 : "transparent"
                            border.width: 1
                            border.color: chipMouse.containsMouse ? KappaTheme.lineStrong : KappaTheme.line

                            Text {
                                id: chipLabel
                                anchors.centerIn: parent
                                textFormat: Text.PlainText
                                text: "/" + parent.modelData.label
                                font.family: Tokens.mono
                                font.pixelSize: 11
                                color: KappaTheme.inkDim
                            }
                            MouseArea {
                                id: chipMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.quickOpenRequested(card.modelData, [parent.modelData.name])
                            }
                        }
                    }
                }
            }
        }
    }

    // Clique no fundo da pasta: limpa a seleção; botão direito abre o menu só com "Colar"
    MouseArea {
        z: -1
        anchors.fill: parent
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        onClicked: function(mouse) {
            if (root.storageMode) return;
            if (mouse.button === Qt.RightButton) root.showMenu(null, mouse.x, mouse.y);
            else root.selectionRequested([]);
        }
    }

    // Fecha o menu ao clicar fora
    MouseArea {
        z: 20
        anchors.fill: parent
        visible: menu.open
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        onPressed: menu.open = false
    }

    Rectangle {
        id: menu
        z: 21
        property bool open: false
        property bool onItem: false
        visible: open
        width: 252
        implicitHeight: menuColumn.implicitHeight + 16
        height: implicitHeight
        radius: root.effectiveRadius
        color: KappaTheme.paperLift
        border.width: 1
        border.color: KappaTheme.line

        Column {
            id: menuColumn
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: 8
            spacing: 2

            Repeater {
                model: {
                    var out = [];
                    if (menu.onItem) {
                        out.push({ id: "open", label: root.isPt ? "Abrir" : "Open", hint: "Enter", enabled: root.selectedNames.length === 1 });
                        out.push({ id: "sep" });
                        out.push({ id: "copy", label: root.isPt ? "Copiar" : "Copy", hint: "Ctrl+C", enabled: true });
                        out.push({ id: "cut", label: root.isPt ? "Recortar" : "Cut", hint: "Ctrl+X", enabled: true });
                    }
                    out.push({ id: "paste", label: root.isPt ? "Colar aqui" : "Paste here", hint: "Ctrl+V", enabled: root.canPaste });
                    out.push({ id: "sep" });
                    out.push({ id: "newFolder", label: root.isPt ? "Nova pasta" : "New folder", hint: "F7", enabled: true });
                    if (menu.onItem) out.push({ id: "rename", label: root.isPt ? "Renomear" : "Rename", hint: "F2", enabled: root.selectedNames.length === 1 });
                    if (menu.onItem) {
                        out.push({ id: "sep" });
                        out.push({ id: "delete", label: root.isPt ? "Excluir" : "Delete", hint: "Del", enabled: true, danger: true });
                    }
                    if (menu.onItem && root.canSendToPane) {
                        out.push({ id: "sep" });
                        out.push({ id: "toCopy", label: root.isPt ? "Copiar para o outro painel" : "Copy to the other pane", hint: "", enabled: true });
                        out.push({ id: "toMove", label: root.isPt ? "Mover para o outro painel" : "Move to the other pane", hint: "", enabled: true });
                    }
                    return out;
                }

                delegate: Item {
                    required property var modelData
                    width: menuColumn.width
                    height: modelData.id === "sep" ? 9 : 32

                    Rectangle {
                        visible: modelData.id === "sep"
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.leftMargin: 4
                        anchors.rightMargin: 4
                        height: 1
                        color: KappaTheme.line
                    }

                    Rectangle {
                        visible: modelData.id !== "sep"
                        anchors.fill: parent
                        radius: Math.min(root.effectiveRadius, 4)
                        color: itemMouse.containsMouse && modelData.enabled ? KappaTheme.tint10 : "transparent"

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 12
                            anchors.rightMargin: 12

                            Text {
                                Layout.fillWidth: true
                                textFormat: Text.PlainText
                                text: modelData.label || ""
                                font.family: Tokens.ui
                                font.pixelSize: 13
                                color: modelData.danger === true ? KappaTheme.sun : (modelData.enabled ? KappaTheme.ink : KappaTheme.inkFaint)
                            }
                            Text {
                                textFormat: Text.PlainText
                                text: modelData.hint || ""
                                font.family: Tokens.mono
                                font.pixelSize: 11
                                color: KappaTheme.inkFaint
                            }
                        }

                        MouseArea {
                            id: itemMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            enabled: modelData.enabled === true
                            onClicked: {
                                menu.open = false;
                                if (modelData.id === "open") root.openSelectedRequested();
                                else if (modelData.id === "rename") root.renameRequested();
                                else if (modelData.id === "newFolder") root.newFolderRequested();
                                else if (modelData.id === "copy") root.copyRequested();
                                else if (modelData.id === "cut") root.cutRequested();
                                else if (modelData.id === "paste") root.pasteRequested();
                                else if (modelData.id === "delete") root.deleteRequested();
                                else if (modelData.id === "toCopy") root.sendToPaneRequested("copy");
                                else if (modelData.id === "toMove") root.sendToPaneRequested("move");
                            }
                        }
                    }
                }
            }
        }
    }
}
