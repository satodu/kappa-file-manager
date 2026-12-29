import QtQuick
import QtQuick.Layouts
import "Kappa/Ui/Singletons"

// Busca e ordenação de um painel do Split View (cada painel tem a sua).
// Expõe a mesma interface de busca da Titlebar, para o App tratar as duas igual.
Rectangle {
    id: root
    implicitHeight: 40
    color: KappaTheme.paper

    property string folderName: ""
    property string sortField: "name"
    property string sortDirection: "asc"
    property alias searchQuery: searchInput.text
    readonly property bool isSearchFocused: searchInput.activeFocus
    readonly property bool isPt: I18n.lang.startsWith("pt")
    readonly property int effectiveRadius: (typeof app !== "undefined" && app && app.systemRadius !== undefined) ? app.systemRadius : Tokens.radius

    readonly property string sortLabel: {
        var fieldName = root.isPt ? "Nome" : "Name";
        if (root.sortField === "type") fieldName = root.isPt ? "Tipo" : "Type";
        else if (root.sortField === "modified") fieldName = root.isPt ? "Data" : "Date";
        else if (root.sortField === "size") fieldName = root.isPt ? "Tamanho" : "Size";
        return fieldName + " " + (root.sortDirection === "asc" ? "↑" : "↓");
    }

    signal searchRequested(string query)
    signal searchCleared()
    signal searchFocused()
    signal leaveRequested()
    signal moveRequested(int delta)
    signal activateRequested()
    signal sortMenuRequested(real posX, real posY)

    function focusSearch() {
        searchInput.forceActiveFocus();
        searchInput.selectAll();
    }

    function appendSearchChar(ch) {
        searchInput.text = searchInput.text + ch;
        searchInput.cursorPosition = searchInput.text.length;
        searchInput.forceActiveFocus();
    }

    function clearSearch() {
        searchInput.text = "";
        searchInput.focus = false;
        root.searchCleared();
    }

    function blur() {
        searchInput.focus = false;
    }

    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: 12
        anchors.rightMargin: 12
        spacing: 8

        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: 28
            radius: root.effectiveRadius
            color: searchInput.activeFocus ? KappaTheme.paperLift : KappaTheme.tint5
            border.width: 1
            border.color: searchInput.activeFocus ? KappaTheme.sun : KappaTheme.line
            Behavior on color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }
            Behavior on border.color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 10
                anchors.rightMargin: 10
                spacing: 8

                Text {
                    textFormat: Text.PlainText
                    text: "󰍉"
                    font.family: Tokens.mono
                    font.pixelSize: 12
                    color: searchInput.activeFocus ? KappaTheme.sun : KappaTheme.inkDim
                }

                TextInput {
                    id: searchInput
                    Layout.fillWidth: true
                    color: KappaTheme.ink
                    font.family: Tokens.ui
                    font.pixelSize: 12
                    verticalAlignment: TextInput.AlignVCenter
                    clip: true

                    Text {
                        textFormat: Text.PlainText
                        anchors.fill: parent
                        text: root.isPt ? ("Buscar em " + root.folderName + "…") : ("Search in " + root.folderName + "…")
                        color: KappaTheme.inkFaint
                        font.family: Tokens.ui
                        font.pixelSize: 12
                        elide: Text.ElideRight
                        visible: !searchInput.text && !searchInput.activeFocus
                        verticalAlignment: Text.AlignVCenter
                    }

                    onTextChanged: root.searchRequested(text)
                    onActiveFocusChanged: if (activeFocus) root.searchFocused()

                    Keys.onEscapePressed: {
                        root.clearSearch();
                        root.leaveRequested();
                    }
                    Keys.onDownPressed: {
                        searchInput.focus = false;
                        root.moveRequested(1);
                    }
                    Keys.onUpPressed: {
                        searchInput.focus = false;
                        root.moveRequested(-1);
                    }
                    Keys.onReturnPressed: root.activateRequested()
                }

                Text {
                    textFormat: Text.PlainText
                    text: "󰅖"
                    font.family: Tokens.mono
                    font.pixelSize: 11
                    color: KappaTheme.inkDim
                    visible: searchInput.text.length > 0
                    MouseArea {
                        anchors.fill: parent
                        anchors.margins: -4
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            root.clearSearch();
                            root.leaveRequested();
                        }
                    }
                }
            }
        }

        // Ordenar / agrupar deste painel
        Rectangle {
            id: sortBtn
            implicitWidth: sortText.implicitWidth + 20
            implicitHeight: 28
            radius: root.effectiveRadius
            color: sortMouse.containsMouse ? KappaTheme.tint10 : "transparent"
            border.width: 1
            border.color: KappaTheme.lineStrong

            Text {
                id: sortText
                textFormat: Text.PlainText
                anchors.centerIn: parent
                text: root.sortLabel
                font.family: Tokens.mono
                font.pixelSize: 11
                font.bold: true
                color: KappaTheme.sun
            }

            scale: sortMouse.pressed ? Motion.pressScale : 1
            Behavior on scale { NumberAnimation { duration: Motion.press; easing.type: Motion.easeOut } }
            Behavior on color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }
            Behavior on border.color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }

            MouseArea {
                id: sortMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                    var map = sortBtn.mapToItem(null, 0, sortBtn.height + 4);
                    root.sortMenuRequested(map.x, map.y);
                }
            }
        }
    }

    Rectangle {
        anchors.bottom: parent.bottom
        anchors.left: parent.left
        anchors.right: parent.right
        height: 1
        color: KappaTheme.lineSoft
    }
}
