import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "Kappa/Ui/Singletons"

// Barra do modo seletor (portal FileChooser): filtro, nome (salvar) e botões. Só emite sinais.
Rectangle {
    id: root
    height: 56
    color: KappaTheme.paperLift

    property string mode: "open"          // "open" | "save" | "dir"
    property string acceptLabel: ""
    property string currentName: ""
    property var filters: []              // [{name, patterns, mimes}]
    property int filterIndex: 0
    property bool canAccept: false
    property string hint: ""
    readonly property bool isPt: I18n.lang.startsWith("pt")
    readonly property bool isSave: root.mode === "save"
    readonly property bool nameOk: !root.isSave || root.nameIsValid(nameField.text)
    readonly property bool acceptable: root.canAccept && root.nameOk

    signal accepted(string name)
    signal cancelRequested()
    signal filterChosen(int index)

    property bool filterMenuOpen: false

    function nameIsValid(n) {
        if (n === "" || n === "." || n === ".." || n.indexOf("/") !== -1 || /[\u0000-\u001f\u007f]/.test(n)) return false;
        try { return unescape(encodeURIComponent(n)).length <= 255; } catch (e) { return false; }
    }

    function submit() {
        if (root.acceptable) root.accepted(nameField.text);
    }

    // Hairline no topo
    Rectangle {
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        height: 1
        color: KappaTheme.line
    }

    Component.onCompleted: {
        if (root.isSave) Qt.callLater(function() {
            nameField.forceActiveFocus();
            var dot = nameField.text.lastIndexOf(".");
            nameField.select(0, dot > 0 ? dot : nameField.text.length);
        });
    }

    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: 20
        anchors.rightMargin: 20
        spacing: 12

        // Filtro (menu simples com os nomes)
        Rectangle {
            id: filterBtn
            visible: root.filters.length > 0
            Layout.preferredHeight: 30
            Layout.preferredWidth: filterLabel.implicitWidth + 28
            radius: Math.min(height / 2, 8)
            color: filterMouse.containsMouse ? KappaTheme.tint5 : "transparent"
            border.width: 1
            border.color: KappaTheme.lineStrong

            Text {
                id: filterLabel
                textFormat: Text.PlainText
                anchors.centerIn: parent
                text: (root.filters[root.filterIndex] ? root.filters[root.filterIndex].name : "") + "  ▾"
                font.family: Tokens.ui
                font.pixelSize: 12
                color: KappaTheme.ink
            }

            MouseArea {
                id: filterMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.filterMenuOpen = !root.filterMenuOpen
            }

            // Lista de filtros acima do botão
            Rectangle {
                visible: root.filterMenuOpen
                z: 20
                anchors.bottom: parent.top
                anchors.bottomMargin: 6
                anchors.left: parent.left
                width: Math.max(filterBtn.width, 200)
                height: filterList.height + 8
                radius: 8
                color: KappaTheme.paper
                border.width: 1
                border.color: KappaTheme.lineStrong

                Column {
                    id: filterList
                    x: 4
                    y: 4
                    width: parent.width - 8
                    Repeater {
                        model: root.filters
                        delegate: Rectangle {
                            required property var modelData
                            required property int index
                            width: filterList.width
                            height: 30
                            radius: 6
                            color: optMouse.containsMouse ? KappaTheme.tint10 : "transparent"
                            Text {
                                textFormat: Text.PlainText
                                anchors.verticalCenter: parent.verticalCenter
                                anchors.left: parent.left
                                anchors.leftMargin: 10
                                text: modelData.name || ""
                                font.family: Tokens.ui
                                font.pixelSize: 12
                                color: index === root.filterIndex ? KappaTheme.sun : KappaTheme.ink
                            }
                            MouseArea {
                                id: optMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                onClicked: {
                                    root.filterMenuOpen = false;
                                    root.filterChosen(index);
                                }
                            }
                        }
                    }
                }
            }
        }

        // Meio: nome (salvar) ou resumo da seleção
        Rectangle {
            visible: root.isSave
            Layout.fillWidth: true
            Layout.preferredHeight: 30
            radius: Math.min(height / 2, 8)
            color: "transparent"
            border.width: 1
            border.color: nameField.activeFocus ? KappaTheme.sun : KappaTheme.lineStrong

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 12
                anchors.rightMargin: 12
                spacing: 8

                Text {
                    textFormat: Text.PlainText
                    text: root.isPt ? "Nome" : "Name"
                    font.family: Tokens.mono
                    font.pixelSize: 11
                    color: KappaTheme.inkDim
                }

                TextField {
                    id: nameField
                    Layout.fillWidth: true
                    text: root.currentName
                    font.family: Tokens.mono
                    font.pixelSize: 13
                    color: KappaTheme.ink
                    selectByMouse: true
                    background: null
                    onAccepted: root.submit()
                }
            }
        }

        Text {
            visible: !root.isSave
            Layout.fillWidth: true
            textFormat: Text.PlainText
            elide: Text.ElideMiddle
            text: root.hint
            font.family: Tokens.ui
            font.pixelSize: 12
            color: KappaTheme.inkDim
        }

        // Cancelar
        Rectangle {
            id: cancelBtn
            Layout.preferredHeight: 30
            Layout.preferredWidth: cancelLabel.implicitWidth + 28
            radius: Math.min(height / 2, 8)
            color: cancelMouse.containsMouse ? KappaTheme.tint5 : "transparent"
            border.width: 1
            border.color: KappaTheme.lineStrong
            scale: cancelMouse.pressed ? Motion.pressScale : 1
            Behavior on scale { NumberAnimation { duration: Motion.press } }

            Text {
                id: cancelLabel
                textFormat: Text.PlainText
                anchors.centerIn: parent
                text: root.isPt ? "Cancelar" : "Cancel"
                font.family: Tokens.ui
                font.pixelSize: 12
                color: KappaTheme.ink
            }

            MouseArea {
                id: cancelMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.cancelRequested()
            }
        }

        // Botão principal
        Rectangle {
            id: acceptBtn
            Layout.preferredHeight: 30
            Layout.preferredWidth: acceptLabelText.implicitWidth + 28
            radius: Math.min(height / 2, 8)
            color: KappaTheme.sun
            opacity: root.acceptable ? 1 : 0.4
            scale: acceptMouse.pressed && root.acceptable ? Motion.pressScale : 1
            Behavior on scale { NumberAnimation { duration: Motion.press } }

            Text {
                id: acceptLabelText
                textFormat: Text.PlainText
                anchors.centerIn: parent
                text: root.acceptLabel
                font.family: Tokens.ui
                font.pixelSize: 12
                font.weight: Font.Medium
                color: KappaTheme.paper
            }

            MouseArea {
                id: acceptMouse
                anchors.fill: parent
                enabled: root.acceptable
                cursorShape: Qt.PointingHandCursor
                onClicked: root.submit()
            }
        }
    }
}
