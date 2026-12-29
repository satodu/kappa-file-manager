import QtQuick
import QtQuick.Layouts
import QtQuick.Effects
import "Kappa/Ui/Singletons"

// Modal de resolução de conflitos ao colar/mover (um item por vez)
Item {
    id: root
    visible: false
    focus: visible

    property var conflicts: []
    property int currentIndex: 0
    property bool applyAll: false
    property var decisions: ({})

    readonly property bool isPt: I18n.lang.startsWith("pt")
    readonly property int effectiveRadius: (typeof app !== "undefined" && app && app.systemRadius !== undefined) ? app.systemRadius : Tokens.radius
    readonly property int totalCount: root.conflicts ? root.conflicts.length : 0
    readonly property int remaining: Math.max(0, root.totalCount - root.currentIndex)
    readonly property var current: (root.currentIndex >= 0 && root.currentIndex < root.totalCount) ? root.conflicts[root.currentIndex] : null
    readonly property bool isFolderConflict: root.current ? (!!root.current.src_is_dir || !!root.current.existing_is_dir) : false
    readonly property bool existingNewer: root.current ? ((root.current.existing_mtime || 0) > (root.current.src_mtime || 0)) : false
    readonly property bool newNewer: root.current ? ((root.current.src_mtime || 0) > (root.current.existing_mtime || 0)) : false

    signal resolved(var policy)
    signal canceled()

    onVisibleChanged: {
        if (visible) {
            root.currentIndex = 0;
            root.applyAll = false;
            root.decisions = ({});
            root.forceActiveFocus();
        }
    }

    function open(list) {
        root.conflicts = list || [];
        root.currentIndex = 0;
        root.applyAll = false;
        root.decisions = ({});
        root.visible = root.conflicts.length > 0;
        if (root.visible) root.forceActiveFocus();
    }

    function close() {
        root.visible = false;
    }

    function formatSize(bytes, isDir) {
        if (isDir) return root.isPt ? "Pasta" : "Folder";
        var b = Number(bytes || 0);
        var sep = root.isPt ? "," : ".";
        if (b < 1024) return b + " B";
        if (b < 1024 * 1024) return (b / 1024).toFixed(1).replace(".", sep) + " KB";
        if (b < 1024 * 1024 * 1024) return (b / (1024 * 1024)).toFixed(1).replace(".", sep) + " MB";
        return (b / (1024 * 1024 * 1024)).toFixed(1).replace(".", sep) + " GB";
    }

    function formatMtime(secs) {
        var s = Number(secs || 0);
        if (s <= 0) return "—";
        var d = new Date(s * 1000);
        var pad = function(n) { return n < 10 ? "0" + n : "" + n; };
        var date = root.isPt
            ? (pad(d.getDate()) + "/" + pad(d.getMonth() + 1) + "/" + d.getFullYear())
            : (d.getFullYear() + "-" + pad(d.getMonth() + 1) + "-" + pad(d.getDate()));
        return date + " " + pad(d.getHours()) + ":" + pad(d.getMinutes());
    }

    function choose(action) {
        if (!root.current) return;
        if (action === "replace" && root.isFolderConflict) return;

        var next = Object.assign({}, root.decisions);
        if (root.applyAll) {
            for (var i = root.currentIndex; i < root.totalCount; i++) {
                var item = root.conflicts[i];
                if (!item) continue;
                var folder = !!item.src_is_dir || !!item.existing_is_dir;
                next[item.name] = (action === "replace" && folder) ? "rename" : action;
            }
            root.decisions = next;
            root.visible = false;
            root.resolved(next);
            return;
        }

        next[root.current.name] = action;
        root.decisions = next;
        if (root.currentIndex + 1 >= root.totalCount) {
            root.visible = false;
            root.resolved(next);
        } else {
            root.currentIndex += 1;
        }
    }

    function cancelAll() {
        root.visible = false;
        root.canceled();
    }

    Keys.onPressed: function(event) {
        if (event.key === Qt.Key_Escape) {
            root.cancelAll();
            event.accepted = true;
        } else if (event.key === Qt.Key_R) {
            root.choose("replace");
            event.accepted = true;
        } else if (event.key === Qt.Key_S) {
            root.choose("skip");
            event.accepted = true;
        } else if (event.key === Qt.Key_K) {
            root.choose("rename");
            event.accepted = true;
        } else if (event.key === Qt.Key_A) {
            if (root.remaining > 1) root.applyAll = !root.applyAll;
            event.accepted = true;
        } else {
            event.accepted = true;
        }
    }

    // Scrim
    Rectangle {
        anchors.fill: parent
        color: Qt.rgba(0, 0, 0, 0.6)
        opacity: root.visible ? 1 : 0
        Behavior on opacity { NumberAnimation { duration: Motion.modal; easing.type: Motion.easeOut } }

        MouseArea {
            anchors.fill: parent
            onClicked: root.cancelAll()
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
        width: 520
        height: content.implicitHeight + 48
        radius: root.effectiveRadius
        color: KappaTheme.paperLift
        border.width: 1
        border.color: KappaTheme.lineStrong
        opacity: root.visible ? 1 : 0
        transform: Translate {
            y: root.visible ? 0 : 8
            Behavior on y { NumberAnimation { duration: Motion.modal; easing.type: Motion.easeOut } }
        }
        Behavior on opacity { NumberAnimation { duration: Motion.modal; easing.type: Motion.easeOut } }

        MouseArea { anchors.fill: parent }

        // Cantos técnicos em L (corner ticks)
        Repeater {
            model: 4
            delegate: Item {
                required property int index
                readonly property bool atRight: index % 2 === 1
                readonly property bool atBottom: index >= 2
                x: atRight ? dialog.width - 13 : 6
                y: atBottom ? dialog.height - 13 : 6
                width: 7
                height: 7
                Rectangle {
                    width: 7; height: 1; color: KappaTheme.sun
                    y: parent.atBottom ? 6 : 0
                }
                Rectangle {
                    width: 1; height: 7; color: KappaTheme.sun
                    x: parent.atRight ? 6 : 0
                }
            }
        }

        ColumnLayout {
            id: content
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: 24
            spacing: 16

            // Cabeçalho
            RowLayout {
                Layout.fillWidth: true
                spacing: 12

                Rectangle {
                    Layout.preferredWidth: 36
                    Layout.preferredHeight: 36
                    radius: 18
                    color: "transparent"
                    border.width: 1.5
                    border.color: KappaTheme.sun

                    Text {
                        textFormat: Text.PlainText
                        anchors.centerIn: parent
                        text: "重"
                        font.family: Tokens.jp
                        font.pixelSize: 18
                        font.bold: true
                        color: KappaTheme.sun
                    }
                }

                ColumnLayout {
                    spacing: 3

                    RowLayout {
                        spacing: 8
                        Text {
                            textFormat: Text.PlainText
                            text: "//"
                            font.family: Tokens.mono
                            font.pixelSize: 11
                            color: KappaTheme.inkDim
                        }
                        Text {
                            textFormat: Text.PlainText
                            text: root.isPt ? "CONFLITO_" : "CONFLICT_"
                            font.family: Tokens.ui
                            font.pixelSize: 11
                            font.weight: Font.Medium
                            font.letterSpacing: 2.2
                            color: KappaTheme.sun
                        }
                        Text {
                            textFormat: Text.PlainText
                            visible: root.totalCount > 1
                            text: (root.currentIndex + 1) + " / " + root.totalCount
                            font.family: Tokens.mono
                            font.pixelSize: 11
                            color: KappaTheme.inkDim
                        }
                    }

                    Text {
                        textFormat: Text.PlainText
                        text: root.isPt ? "Já existe um item com esse nome" : "An item with this name already exists"
                        font.family: Tokens.display
                        font.pixelSize: 19
                        color: KappaTheme.ink
                    }
                }

                Item { Layout.fillWidth: true }

                Text {
                    textFormat: Text.PlainText
                    text: "esc"
                    font.family: Tokens.mono
                    font.pixelSize: 11
                    color: KappaTheme.inkDim
                    Layout.alignment: Qt.AlignTop
                }
            }

            // Nome do arquivo em conflito
            Rectangle {
                Layout.fillWidth: true
                implicitHeight: 36
                radius: Math.max(0, root.effectiveRadius - 2)
                color: KappaTheme.paper
                border.width: 1
                border.color: KappaTheme.line

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 12
                    anchors.rightMargin: 12
                    spacing: 8

                    Text {
                        textFormat: Text.PlainText
                        text: root.isFolderConflict ? "▣" : "▤"
                        font.family: Tokens.mono
                        font.pixelSize: 13
                        color: KappaTheme.sun
                    }
                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        text: root.current ? root.current.name : ""
                        elide: Text.ElideMiddle
                        font.family: Tokens.ui
                        font.pixelSize: 13
                        font.bold: true
                        color: KappaTheme.ink
                    }
                }
            }

            // Comparação: Existente vs Novo
            RowLayout {
                Layout.fillWidth: true
                spacing: 12

                // Coluna Existente
                Rectangle {
                    Layout.fillWidth: true
                    implicitHeight: existingCol.implicitHeight + 24
                    radius: Math.max(0, root.effectiveRadius - 2)
                    color: KappaTheme.paper
                    border.width: 1
                    border.color: root.existingNewer ? KappaTheme.sun : KappaTheme.line

                    ColumnLayout {
                        id: existingCol
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.margins: 12
                        spacing: 6

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 6
                            Text {
                                textFormat: Text.PlainText
                                text: root.isPt ? "Existente" : "Existing"
                                font.family: Tokens.ui
                                font.pixelSize: 12
                                font.bold: true
                                color: KappaTheme.ink
                            }
                            Item { Layout.fillWidth: true }
                            Rectangle {
                                visible: root.existingNewer
                                implicitWidth: existingNewerLabel.implicitWidth + 10
                                implicitHeight: 16
                                radius: 3
                                color: KappaTheme.sun
                                Text {
                                    id: existingNewerLabel
                                    textFormat: Text.PlainText
                                    anchors.centerIn: parent
                                    text: root.isPt ? "mais novo" : "newer"
                                    font.family: Tokens.mono
                                    font.pixelSize: 10
                                    font.bold: true
                                    color: KappaTheme.inkOnBone
                                }
                            }
                        }

                        Text {
                            textFormat: Text.PlainText
                            text: root.current ? root.formatSize(root.current.existing_size, root.current.existing_is_dir) : "—"
                            font.family: Tokens.mono
                            font.pixelSize: 11
                            color: KappaTheme.inkDim
                        }

                        Text {
                            textFormat: Text.PlainText
                            text: root.current ? root.formatMtime(root.current.existing_mtime) : "—"
                            font.family: Tokens.mono
                            font.pixelSize: 11
                            color: KappaTheme.inkDim
                        }
                    }
                }

                // Coluna Novo
                Rectangle {
                    Layout.fillWidth: true
                    implicitHeight: newCol.implicitHeight + 24
                    radius: Math.max(0, root.effectiveRadius - 2)
                    color: KappaTheme.paper
                    border.width: 1
                    border.color: root.newNewer ? KappaTheme.sun : KappaTheme.line

                    ColumnLayout {
                        id: newCol
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.margins: 12
                        spacing: 6

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 6
                            Text {
                                textFormat: Text.PlainText
                                text: root.isPt ? "Novo" : "New"
                                font.family: Tokens.ui
                                font.pixelSize: 12
                                font.bold: true
                                color: KappaTheme.ink
                            }
                            Item { Layout.fillWidth: true }
                            Rectangle {
                                visible: root.newNewer
                                implicitWidth: newNewerLabel.implicitWidth + 10
                                implicitHeight: 16
                                radius: 3
                                color: KappaTheme.sun
                                Text {
                                    id: newNewerLabel
                                    textFormat: Text.PlainText
                                    anchors.centerIn: parent
                                    text: root.isPt ? "mais novo" : "newer"
                                    font.family: Tokens.mono
                                    font.pixelSize: 10
                                    font.bold: true
                                    color: KappaTheme.inkOnBone
                                }
                            }
                        }

                        Text {
                            textFormat: Text.PlainText
                            text: root.current ? root.formatSize(root.current.src_size, root.current.src_is_dir) : "—"
                            font.family: Tokens.mono
                            font.pixelSize: 11
                            color: KappaTheme.inkDim
                        }

                        Text {
                            textFormat: Text.PlainText
                            text: root.current ? root.formatMtime(root.current.src_mtime) : "—"
                            font.family: Tokens.mono
                            font.pixelSize: 11
                            color: KappaTheme.inkDim
                        }
                    }
                }
            }

            // Aplicar a todos os restantes
            RowLayout {
                Layout.fillWidth: true
                visible: root.remaining > 1
                spacing: 10

                Rectangle {
                    Layout.preferredWidth: 16
                    Layout.preferredHeight: 16
                    radius: 4
                    color: "transparent"
                    border.width: 1.5
                    border.color: KappaTheme.sun

                    Text {
                        textFormat: Text.PlainText
                        anchors.centerIn: parent
                        visible: root.applyAll
                        text: "✓"
                        font.pixelSize: 11
                        color: KappaTheme.sun
                    }
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.applyAll = !root.applyAll
                    }
                }

                Text {
                    textFormat: Text.PlainText
                    text: root.isPt
                        ? ("Aplicar a todos os " + root.remaining + " restantes")
                        : ("Apply to all " + root.remaining + " remaining")
                    font.family: Tokens.ui
                    font.pixelSize: 12
                    color: KappaTheme.ink

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.applyAll = !root.applyAll
                    }
                }

                Text {
                    textFormat: Text.PlainText
                    text: "[A]"
                    font.family: Tokens.mono
                    font.pixelSize: 10
                    color: KappaTheme.inkFaint
                }

                Item { Layout.fillWidth: true }
            }

            Rectangle {
                Layout.fillWidth: true
                height: 1
                color: KappaTheme.line
            }

            // Botões de ação
            RowLayout {
                Layout.fillWidth: true
                spacing: 8

                // Substituir
                ColumnLayout {
                    spacing: 4

                    Rectangle {
                        implicitWidth: replaceLabel.implicitWidth + 32
                        implicitHeight: 32
                        radius: root.effectiveRadius
                        color: KappaTheme.sun
                        opacity: root.isFolderConflict ? 0.4 : 1.0
                        scale: replaceArea.pressed ? Motion.pressScale : 1
                        Behavior on scale { NumberAnimation { duration: Motion.press; easing.type: Motion.easeOut } }

                        Text {
                            id: replaceLabel
                            textFormat: Text.PlainText
                            anchors.centerIn: parent
                            text: root.isPt ? "Substituir  [R]" : "Replace  [R]"
                            font.family: Tokens.ui
                            font.pixelSize: 12
                            font.bold: true
                            color: KappaTheme.inkOnBone
                        }
                        MouseArea {
                            id: replaceArea
                            anchors.fill: parent
                            enabled: !root.isFolderConflict
                            cursorShape: root.isFolderConflict ? Qt.ArrowCursor : Qt.PointingHandCursor
                            onClicked: root.choose("replace")
                        }
                    }

                    Text {
                        textFormat: Text.PlainText
                        text: root.isFolderConflict
                            ? (root.isPt ? "pastas não são substituídas" : "folders are not replaced")
                            : (root.isPt ? "o atual vai para a lixeira" : "current goes to trash")
                        font.family: Tokens.mono
                        font.pixelSize: 10
                        color: KappaTheme.inkDim
                    }
                }

                Item { Layout.fillWidth: true }

                // Pular
                Rectangle {
                    Layout.alignment: Qt.AlignTop
                    implicitWidth: skipLabel.implicitWidth + 28
                    implicitHeight: 32
                    radius: root.effectiveRadius
                    color: skipArea.containsMouse ? KappaTheme.tint10 : "transparent"
                    border.width: 1
                    border.color: KappaTheme.line
                    scale: skipArea.pressed ? Motion.pressScale : 1
                    Behavior on color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }
                    Behavior on scale { NumberAnimation { duration: Motion.press; easing.type: Motion.easeOut } }

                    Text {
                        id: skipLabel
                        textFormat: Text.PlainText
                        anchors.centerIn: parent
                        text: root.isPt ? "Pular  [S]" : "Skip  [S]"
                        font.family: Tokens.ui
                        font.pixelSize: 12
                        color: KappaTheme.ink
                    }
                    MouseArea {
                        id: skipArea
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.choose("skip")
                    }
                }

                // Manter os dois
                Rectangle {
                    Layout.alignment: Qt.AlignTop
                    implicitWidth: keepLabel.implicitWidth + 28
                    implicitHeight: 32
                    radius: root.effectiveRadius
                    color: keepArea.containsMouse ? KappaTheme.tint10 : "transparent"
                    border.width: 1
                    border.color: KappaTheme.lineStrong
                    scale: keepArea.pressed ? Motion.pressScale : 1
                    Behavior on color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }
                    Behavior on scale { NumberAnimation { duration: Motion.press; easing.type: Motion.easeOut } }

                    Text {
                        id: keepLabel
                        textFormat: Text.PlainText
                        anchors.centerIn: parent
                        text: root.isPt ? "Manter os dois  [K]" : "Keep both  [K]"
                        font.family: Tokens.ui
                        font.pixelSize: 12
                        color: KappaTheme.ink
                    }
                    MouseArea {
                        id: keepArea
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.choose("rename")
                    }
                }
            }
        }
    }
}
