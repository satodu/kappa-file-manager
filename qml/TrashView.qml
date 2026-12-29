import QtQuick
import QtQuick.Layouts
import QtQuick.Effects
import Quickshell.Io
import "Kappa/Ui/Singletons"

// Lixeira navegável (viewMode "trash"): lista, restaura e purga pelo backend (--trash-*-json/--trash-*).
// A lista vem de --trash-list-json; restaurar/purgar/esvaziar são sinais para o App executar.
Item {
    id: root
    focus: visible

    property var items: []
    property var selectedIds: []
    property string anchorId: ""
    property int itemCount: items.length
    property var menuItem: null
    property real menuX: 0
    property real menuY: 0

    signal restoreRequested(var ids)
    signal purgeRequested(var ids)
    signal emptyRequested()
    signal exitRequested()

    readonly property bool isPt: I18n.lang.startsWith("pt")
    readonly property int effectiveRadius: (typeof app !== "undefined" && app && app.systemRadius !== undefined) ? app.systemRadius : Tokens.radius

    function refreshTrash() {
        if (!listProc.running) listProc.running = true;
    }
    onVisibleChanged: if (visible) refreshTrash()

    Process {
        id: listProc
        command: [app.backendBin, "--trash-list-json"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    var parsed = JSON.parse(this.text);
                    if (parsed.ok) {
                        root.items = parsed.items || [];
                        var alive = {};
                        for (var i = 0; i < root.items.length; i++) alive[root.items[i].id] = true;
                        root.selectedIds = root.selectedIds.filter(function(id) { return alive[id]; });
                    } else if (parsed.error) {
                        app.errorMessage = parsed.error;
                    }
                } catch (e) {
                    app.errorMessage = app.isPt ? "Resposta inválida da lixeira." : "Invalid trash response.";
                }
            }
        }
    }

    function indexOfId(id) {
        for (var i = 0; i < root.items.length; i++) if (root.items[i].id === id) return i;
        return -1;
    }
    function clickRow(item, modifiers) {
        var ctrl = (modifiers & Qt.ControlModifier) !== 0;
        var shift = (modifiers & Qt.ShiftModifier) !== 0;
        var at = root.indexOfId(item.id);
        if (shift && root.anchorId !== "" && root.indexOfId(root.anchorId) >= 0) {
            var a = root.indexOfId(root.anchorId);
            var lo = Math.min(a, at), hi = Math.max(a, at);
            var range = [];
            for (var i = lo; i <= hi; i++) range.push(root.items[i].id);
            root.selectedIds = range;
        } else if (ctrl) {
            var sel = root.selectedIds.slice();
            var p = sel.indexOf(item.id);
            if (p >= 0) sel.splice(p, 1); else sel.push(item.id);
            root.selectedIds = sel;
            root.anchorId = item.id;
        } else {
            root.selectedIds = [item.id];
            root.anchorId = item.id;
        }
        root.forceActiveFocus();
    }
    function targets() {
        var out = [];
        for (var i = 0; i < root.items.length; i++)
            if (root.selectedIds.indexOf(root.items[i].id) >= 0) out.push(root.items[i]);
        return out;
    }
    function requestRestore() {
        var t = root.targets();
        if (t.length > 0) root.restoreRequested(t.map(function(it) { return it.id; }));
    }
    function requestPurge() {
        var t = root.targets();
        if (t.length === 0) return;
        purgeModal.open(t, true, false);
    }
    function requestEmpty() {
        if (root.items.length === 0) return;
        emptyModal.open(root.items.slice(), true, false);
    }

    Keys.onPressed: function(event) {
        if (event.key === Qt.Key_Escape) { root.exitRequested(); event.accepted = true; }
        else if (event.key === Qt.Key_Up || event.key === Qt.Key_Down) {
            var cur = root.selectedIds.length === 1 ? root.indexOfId(root.selectedIds[0]) : -1;
            var next = event.key === Qt.Key_Up ? Math.max(0, cur - 1) : Math.min(root.items.length - 1, cur + 1);
            if (root.items.length > 0 && next >= 0) {
                root.selectedIds = [root.items[next].id];
                root.anchorId = root.items[next].id;
            }
            event.accepted = true;
        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            root.requestRestore(); event.accepted = true;
        } else if (event.key === Qt.Key_Delete) {
            root.requestPurge(); event.accepted = true;
        }
    }

    TechCrosses { id: bgCrosses }

    // Marca d'água monumental: kanji 空 no canto inferior direito
    Text {
        textFormat: Text.PlainText
        anchors.right: parent.right
        anchors.rightMargin: -24
        anchors.bottom: parent.bottom
        anchors.bottomMargin: -110
        text: "空"
        font.family: Tokens.jp
        font.pixelSize: 440
        font.bold: true
        color: KappaTheme.ink
        opacity: 0.035
        z: 0
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.leftMargin: 32
        anchors.rightMargin: 32
        anchors.topMargin: 24
        anchors.bottomMargin: 20
        spacing: 16

        RowLayout {
            Layout.fillWidth: true
            spacing: 12
            Text {
                textFormat: Text.PlainText
                text: "//"
                font.family: Tokens.mono
                font.pixelSize: 11
                color: KappaTheme.sun
            }
            Text {
                textFormat: Text.PlainText
                text: root.isPt ? "08 // LIXEIRA" : "08 // TRASH"
                font.family: Tokens.ui
                font.pixelSize: 13
                font.weight: Font.Medium
                font.letterSpacing: 2.2
                color: KappaTheme.ink
            }
            Text {
                textFormat: Text.PlainText
                text: root.isPt ? (root.items.length === 1 ? "1 item" : root.items.length + " itens") : (root.items.length === 1 ? "1 item" : root.items.length + " items")
                font.family: Tokens.mono
                font.pixelSize: 11
                color: KappaTheme.inkDim
            }
            Item { Layout.fillWidth: true }
            TrashButton {
                caption: root.isPt ? "Restaurar" : "Restore"
                canUse: root.selectedIds.length > 0
                isPrimary: true
                onClicked: root.requestRestore()
            }
            TrashButton {
                caption: root.isPt ? "Excluir permanentemente" : "Delete permanently"
                canUse: root.selectedIds.length > 0
                isDanger: true
                onClicked: root.requestPurge()
            }
            TrashButton {
                caption: root.isPt ? "Esvaziar lixeira" : "Empty trash"
                canUse: root.items.length > 0
                isDanger: true
                onClicked: root.requestEmpty()
            }
        }

        Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: KappaTheme.line }

        Flickable {
            Layout.fillWidth: true
            Layout.fillHeight: true
            contentWidth: width
            contentHeight: rowsCol.implicitHeight
            flickableDirection: Flickable.VerticalFlick
            boundsBehavior: Flickable.StopAtBounds
            clip: true

            Column {
                id: rowsCol
                width: parent.width
                spacing: 2

                Repeater {
                    model: root.items
                    delegate: Rectangle {
                        required property var modelData
                        required property int index
                        readonly property bool chosen: root.selectedIds.indexOf(modelData.id) >= 0
                        width: rowsCol.width
                        height: 44
                        radius: root.effectiveRadius
                        color: chosen ? KappaTheme.tint10 : (rowMouse.containsMouse ? KappaTheme.tint5 : "transparent")
                        Behavior on color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }

                        Rectangle {
                            anchors.left: parent.left
                            anchors.top: parent.top
                            anchors.bottom: parent.bottom
                            width: 2
                            color: KappaTheme.sun
                            opacity: parent.chosen ? 1 : 0
                            Behavior on opacity { NumberAnimation { duration: Motion.select; easing.type: Motion.easeOut } }
                        }

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 12
                            anchors.rightMargin: 12
                            spacing: 12

                            Text {
                                textFormat: Text.PlainText
                                text: modelData.is_dir ? "󰉋" : "󰈙"
                                font.family: Tokens.mono
                                font.pixelSize: 15
                                color: chosen ? KappaTheme.sun : KappaTheme.inkDim
                            }
                            Text {
                                textFormat: Text.PlainText
                                Layout.preferredWidth: 260
                                text: modelData.name
                                elide: Text.ElideRight
                                font.family: Tokens.ui
                                font.pixelSize: 13
                                color: KappaTheme.ink
                            }
                            Text {
                                textFormat: Text.PlainText
                                Layout.fillWidth: true
                                text: modelData.original_path
                                elide: Text.ElideMiddle
                                font.family: Tokens.mono
                                font.pixelSize: 11
                                color: KappaTheme.inkDim
                            }
                            Text {
                                textFormat: Text.PlainText
                                Layout.preferredWidth: 110
                                text: modelData.deleted_formatted
                                font.family: Tokens.mono
                                font.pixelSize: 11
                                color: KappaTheme.inkDim
                            }
                            Text {
                                textFormat: Text.PlainText
                                Layout.preferredWidth: 90
                                horizontalAlignment: Text.AlignRight
                                text: modelData.size_formatted
                                font.family: Tokens.mono
                                font.pixelSize: 11
                                color: KappaTheme.inkDim
                            }
                        }

                        MouseArea {
                            id: rowMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            acceptedButtons: Qt.LeftButton | Qt.RightButton
                            onClicked: function(event) {
                                if (event.button === Qt.RightButton) {
                                    if (root.selectedIds.indexOf(modelData.id) < 0)
                                        root.clickRow(modelData, 0);
                                    root.menuItem = modelData;
                                    var pos = parent.mapToItem(root, event.x, event.y);
                                    root.menuX = pos.x; root.menuY = pos.y;
                                    ctxMenu.visible = true;
                                } else {
                                    ctxMenu.visible = false;
                                    root.clickRow(modelData, event.modifiers);
                                    root.forceActiveFocus();
                                }
                            }
                            onDoubleClicked: function() {
                                if (root.selectedIds.indexOf(modelData.id) < 0)
                                    root.clickRow(modelData, 0);
                                root.requestRestore();
                            }
                        }
                    }
                }
            }

            // Estado vazio: kanji monumental já está no fundo; aqui só a frase
            ColumnLayout {
                anchors.centerIn: parent
                visible: root.items.length === 0
                spacing: 8
                Text {
                    textFormat: Text.PlainText
                    Layout.alignment: Qt.AlignHCenter
                    text: root.isPt ? "Lixeira vazia" : "Trash is empty"
                    font.family: Tokens.display
                    font.pixelSize: 22
                    color: KappaTheme.inkDim
                }
                Text {
                    textFormat: Text.PlainText
                    Layout.alignment: Qt.AlignHCenter
                    text: root.isPt ? "Nada por aqui. Itens excluídos aparecem aqui e podem ser restaurados." : "Nothing here. Deleted items show up here and can be restored."
                    font.family: Tokens.ui
                    font.pixelSize: 12
                    color: KappaTheme.inkFaint
                }
            }
        }
    }

    // Menu de contexto da lixeira: só Restaurar / Excluir permanentemente
    Item {
        id: ctxMenu
        z: 100
        visible: false
        x: Math.max(0, Math.min(root.menuX, root.width - 240))
        y: Math.max(0, Math.min(root.menuY, root.height - 84))
        width: 232
        height: 76

        MultiEffect {
            source: ctxCard
            anchors.fill: ctxCard
            shadowEnabled: true
            shadowColor: Qt.rgba(0, 0, 0, 0.65)
            shadowVerticalOffset: 14
            shadowBlur: 0.8
        }
        Rectangle {
            id: ctxCard
            anchors.fill: parent
            radius: root.effectiveRadius
            color: KappaTheme.paperLift
            border.width: 1
            border.color: KappaTheme.lineStrong
            opacity: ctxMenu.visible ? 1 : 0
            Behavior on opacity { NumberAnimation { duration: Motion.menu; easing.type: Motion.easeOut } }

            ColumnLayout {
                anchors.fill: parent
                anchors.margins: 6
                spacing: 2
                TrashMenuRow {
                    caption: root.isPt ? "Restaurar" : "Restore"
                    accent: false
                    onClicked: { ctxMenu.visible = false; root.requestRestore(); }
                }
                TrashMenuRow {
                    caption: root.isPt ? "Excluir permanentemente" : "Delete permanently"
                    accent: true
                    onClicked: { ctxMenu.visible = false; root.requestPurge(); }
                }
            }
        }
    }

    DeleteModal {
        id: purgeModal
        z: 120
        anchors.fill: parent
        onConfirmed: {
            var ids = purgeModal.targets.map(function(t) { return t.id; });
            purgeModal.close();
            root.purgeRequested(ids);
            root.forceActiveFocus();
        }
        onCancelled: { purgeModal.close(); root.forceActiveFocus(); }
    }
    DeleteModal {
        id: emptyModal
        z: 120
        anchors.fill: parent
        onConfirmed: {
            emptyModal.close();
            root.emptyRequested();
            root.forceActiveFocus();
        }
        onCancelled: { emptyModal.close(); root.forceActiveFocus(); }
    }

    component TrashButton: Rectangle {
        id: btn
        property string caption: ""
        property bool canUse: true
        property bool isPrimary: false
        property bool isDanger: false
        signal clicked()
        implicitWidth: btnLabel.implicitWidth + 28
        implicitHeight: 32
        radius: root.effectiveRadius
        opacity: canUse ? 1 : 0.4
        color: isPrimary ? KappaTheme.sun : (btnMouse.containsMouse && canUse ? KappaTheme.tint10 : "transparent")
        border.width: 1
        border.color: isDanger ? KappaTheme.sun : KappaTheme.lineStrong
        scale: btnMouse.pressed && canUse ? Motion.pressScale : 1
        Behavior on color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }
        Behavior on scale { NumberAnimation { duration: Motion.press; easing.type: Motion.easeOut } }
        Text {
            id: btnLabel
            textFormat: Text.PlainText
            anchors.centerIn: parent
            text: btn.caption
            font.family: Tokens.ui
            font.pixelSize: 12
            font.bold: btn.isPrimary
            color: btn.isPrimary ? KappaTheme.inkOnBone : (btn.isDanger ? KappaTheme.sun : KappaTheme.ink)
        }
        MouseArea {
            id: btnMouse
            anchors.fill: parent
            hoverEnabled: true
            enabled: btn.canUse
            cursorShape: Qt.PointingHandCursor
            onClicked: btn.clicked()
        }
    }

    component TrashMenuRow: Rectangle {
        id: mrow
        property string caption: ""
        property bool accent: false
        signal clicked()
        Layout.fillWidth: true
        Layout.preferredHeight: 30
        radius: root.effectiveRadius
        color: mrowMouse.containsMouse ? KappaTheme.tint10 : "transparent"
        Behavior on color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }
        Text {
            textFormat: Text.PlainText
            anchors.left: parent.left
            anchors.leftMargin: 10
            anchors.verticalCenter: parent.verticalCenter
            text: mrow.caption
            font.family: Tokens.ui
            font.pixelSize: 13
            color: mrow.accent ? KappaTheme.sun : KappaTheme.ink
        }
        MouseArea {
            id: mrowMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: mrow.clicked()
        }
    }
}
