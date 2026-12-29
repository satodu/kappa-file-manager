import QtQuick
import QtQuick.Layouts
import "Kappa/Ui/Singletons"

Rectangle {
    id: root
    width: 268
    color: KappaTheme.paper

    property string currentPath: ""
    property var placesList: []
    property var devicesList: []
    property var pinnedList: []
    property bool canPin: false
    property var cloudList: []
    property var mtpList: []
    // Id do celular MTP aberto na visão principal (vazio fora da visão MTP)
    property string activeMtpId: ""
    property string cloudBusy: ""
    signal cloudClicked(var remote)
    signal cloudUnmountRequested(string name)
    property var sshList: []
    property bool sshAvailable: false
    property string sshBusy: ""
    signal sshClicked(var server)
    signal sshUnmountRequested(string name)
    signal sshForgetRequested(string name)
    signal sshConnectRequested()
    signal pinDropped()
    signal dropRequested(var paths, string destDir)
    signal unpinRequested(string path)
    signal navigateRequested(string path)
    signal trashClicked()
    property bool trashActive: false
    signal kdeDeviceClicked(var device)
    signal mtpClicked(var device)
    signal deviceMountRequested(var device)
    signal deviceEjectRequested(string blockOrPath)

    readonly property bool isPt: I18n.lang.startsWith("pt")

    // Bytes em base 1024 (como o lsblk): "412.3 GB" / "412,3 GB" conforme o idioma
    function formatBytes(n) {
        var units = ["B", "KB", "MB", "GB", "TB", "PB"];
        var i = 0;
        var v = n;
        while (v >= 1024 && i < units.length - 1) { v /= 1024; i++; }
        var t = (i === 0 || v >= 100) ? Math.round(v).toString() : v.toFixed(1);
        return (root.isPt ? t.replace(".", ",") : t) + " " + units[i];
    }

    // Soltar arquivos numa pasta da barra lateral: só arrasto do próprio Kappa (app.draggingPaths)
    function canDropOn(dest) {
        return (typeof app !== "undefined" && app) ? app.canDropOn(dest) : false;
    }
    function dropOn(dest) {
        if (!canDropOn(dest)) return;
        root.dropRequested(app.draggingPaths.slice(), dest);
    }

    readonly property int effectiveRadius: (typeof app !== "undefined" && app && app.systemRadius !== undefined) ? app.systemRadius : Tokens.radius

    PixelGlyphs { id: glyphs }

    // Só reage a arrasto que nasceu no Kappa (canPin); o que for solto vindo de fora é ignorado
    DropArea {
        id: pinDrop
        anchors.fill: parent
        keys: ["text/uri-list"]
        onEntered: function(drag) { drag.accepted = root.canPin; }
        onDropped: function(drop) {
            if (root.canPin) { drop.accept(Qt.CopyAction); root.pinDropped(); }
            else drop.accepted = false;
        }
    }

    // Arrastando uma pasta do Kappa: contorno pulsante convida a soltar aqui para fixar em Lugares
    Rectangle {
        anchors.fill: parent
        anchors.margins: 4
        radius: root.effectiveRadius
        color: pinDrop.containsDrag ? KappaTheme.tint10 : "transparent"
        border.width: 1
        border.color: KappaTheme.sun
        opacity: root.canPin ? (pinDrop.containsDrag ? 1 : pinPulse) : 0
        visible: opacity > 0
        property real pinPulse: 0.35
        Behavior on opacity { NumberAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }
        SequentialAnimation on pinPulse {
            running: root.canPin && !pinDrop.containsDrag
            loops: Animation.Infinite
            NumberAnimation { from: 0.25; to: 0.7; duration: 700; easing.type: Easing.InOutSine }
            NumberAnimation { from: 0.7; to: 0.25; duration: 700; easing.type: Easing.InOutSine }
        }
    }

    // Seções roláveis: em janela baixa a lista rola e a marginalia fica fixa no rodapé
    Flickable {
        id: scroller
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.bottom: marginalia.top
        anchors.topMargin: 24
        anchors.bottomMargin: 8
        clip: true
        contentWidth: width
        contentHeight: sections.implicitHeight
        flickableDirection: Flickable.VerticalFlick
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height

    ColumnLayout {
        id: sections
        x: 16
        width: scroller.width - 32
        height: implicitHeight
        spacing: 4

        // 1. Cabeçalho da Seção Lugares (Nó 121: 236x20)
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
                text: root.isPt ? "LUGARES_" : "PLACES_"
                font.family: Tokens.ui
                font.pixelSize: 11
                font.bold: true
                color: KappaTheme.inkDim
            }

            // Régua brutalista com Tick no final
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

        // 2. Lista de Lugares Padrão (Itens de 236x36)
        Repeater {
            model: root.placesList

            delegate: Rectangle {
                required property var modelData
                Layout.fillWidth: true
                Layout.preferredHeight: 36
                radius: root.effectiveRadius
                color: {
                    if (root.currentPath === modelData.path) {
                        return KappaTheme.tint10
                    }
                    return itemMouse.containsMouse ? KappaTheme.tint5 : "transparent"
                }

                // Borda vertical vermillion de seleção ativa
                Rectangle {
                    anchors.left: parent.left
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    width: 2
                    color: KappaTheme.sun
                    opacity: root.currentPath === modelData.path ? 1 : 0
                    Behavior on opacity { NumberAnimation { duration: Motion.select; easing.type: Motion.easeOut } }
                }

                scale: itemMouse.pressed ? Motion.pressScale : 1
                Behavior on scale { NumberAnimation { duration: Motion.press; easing.type: Motion.easeOut } }
                Behavior on color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }
                Behavior on border.color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }



                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 12
                    anchors.rightMargin: 12
                    spacing: 12

                    Text {
                        textFormat: Text.PlainText
                        text: {
                            switch(modelData.icon_name) {
                                case "home": return "󰋜"
                                case "doc": return "󰈙"
                                case "down": return "󰉍"
                                case "img": return "󰋩"
                                case "music": return "󰎆"
                                case "video": return "󰕧"
                                default: return "󰉋"
                            }
                        }
                        font.family: Tokens.mono
                        font.pixelSize: 14
                        color: root.currentPath === modelData.path ? KappaTheme.sun : KappaTheme.inkDim
                    }

                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        text: modelData.label
                        font.family: Tokens.ui
                        font.pixelSize: 13
                        color: root.currentPath === modelData.path ? KappaTheme.ink : KappaTheme.inkDim
                        elide: Text.ElideRight
                    }
                }

                // Soltar arquivos do Kappa aqui: pergunta se copia ou move para esta pasta
                DropArea {
                    id: placeDrop
                    z: 5
                    anchors.fill: parent
                    keys: ["text/uri-list"]
                    onEntered: function(drag) { app.adoptDrag(drag); drag.accepted = root.canDropOn(modelData.path); }
                    onExited: app.releaseDrag()
                    onDropped: function(drop) { drop.accept(Qt.CopyAction); root.dropOn(modelData.path); app.releaseDrag(); }
                    Rectangle {
                        anchors.fill: parent
                        visible: placeDrop.containsDrag
                        radius: root.effectiveRadius
                        color: KappaTheme.tint10
                        border.width: 1
                        border.color: KappaTheme.sun
                    }
                }

                MouseArea {
                    id: itemMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        root.navigateRequested(modelData.path);
                        if (typeof app !== "undefined" && app) app.forceActiveFocus();
                    }
                }
            }
        }

        // 2a. Lixeira (fim de LUGARES_): abre a visão dedicada da lixeira
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: 36
            radius: root.effectiveRadius
            color: root.trashActive ? KappaTheme.tint10 : (trashMouse.containsMouse ? KappaTheme.tint5 : "transparent")

            Rectangle {
                anchors.left: parent.left
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                width: 2
                color: KappaTheme.sun
                opacity: root.trashActive ? 1 : 0
                Behavior on opacity { NumberAnimation { duration: Motion.select; easing.type: Motion.easeOut } }
            }

            scale: trashMouse.pressed ? Motion.pressScale : 1
            Behavior on scale { NumberAnimation { duration: Motion.press; easing.type: Motion.easeOut } }
            Behavior on color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 12
                anchors.rightMargin: 12
                spacing: 12

                Text {
                    textFormat: Text.PlainText
                    text: "󰩹"
                    font.family: Tokens.mono
                    font.pixelSize: 14
                    color: root.trashActive ? KappaTheme.sun : KappaTheme.inkDim
                }
                Text {
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    text: root.isPt ? "Lixeira" : "Trash"
                    font.family: Tokens.ui
                    font.pixelSize: 13
                    color: root.trashActive ? KappaTheme.ink : KappaTheme.inkDim
                    elide: Text.ElideRight
                }
            }
            MouseArea {
                id: trashMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                    root.trashClicked();
                    if (typeof app !== "undefined" && app) app.forceActiveFocus();
                }
            }
        }

        // 2b. Atalhos fixados pelo usuário (kanji aleatório no lugar do ícone)
        Repeater {
            model: root.pinnedList

            delegate: Rectangle {
                id: pinItem
                required property var modelData
                Layout.fillWidth: true
                Layout.preferredHeight: 36
                radius: root.effectiveRadius
                color: root.currentPath === modelData.path ? KappaTheme.tint10 : (pinMouse.containsMouse ? KappaTheme.tint5 : "transparent")

                Rectangle {
                    anchors.left: parent.left
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    width: 2
                    color: KappaTheme.sun
                    opacity: root.currentPath === modelData.path ? 1 : 0
                    Behavior on opacity { NumberAnimation { duration: Motion.select; easing.type: Motion.easeOut } }
                }

                scale: pinMouse.pressed ? Motion.pressScale : 1
                Behavior on scale { NumberAnimation { duration: Motion.press; easing.type: Motion.easeOut } }
                Behavior on color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }
                Behavior on border.color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }


                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 12
                    anchors.rightMargin: 12
                    spacing: 12

                    Text {
                        textFormat: Text.PlainText
                        Layout.preferredWidth: 16
                        horizontalAlignment: Text.AlignHCenter
                        text: modelData.kanji
                        font.family: Tokens.jp
                        font.pixelSize: 13
                        color: root.currentPath === modelData.path ? KappaTheme.sun : KappaTheme.inkDim
                    }
                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        text: modelData.label
                        font.family: Tokens.ui
                        font.pixelSize: 13
                        color: root.currentPath === modelData.path ? KappaTheme.ink : KappaTheme.inkDim
                        elide: Text.ElideRight
                    }
                    Text {
                        textFormat: Text.PlainText
                        visible: pinMouse.containsMouse || unpinMouse.containsMouse
                        text: "✕"
                        font.family: Tokens.ui
                        font.pixelSize: 11
                        color: unpinMouse.containsMouse ? KappaTheme.sun : KappaTheme.inkFaint
                        scale: unpinMouse.pressed ? Motion.pressScale : 1
                        Behavior on scale { NumberAnimation { duration: Motion.press; easing.type: Motion.easeOut } }
                        MouseArea {
                            id: unpinMouse
                            anchors.fill: parent
                            anchors.margins: -6
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.unpinRequested(modelData.path)
                        }
                    }
                }

                // Soltar arquivos do Kappa aqui: pergunta se copia ou move para esta pasta
                DropArea {
                    id: pinDropRow
                    z: 5
                    anchors.fill: parent
                    keys: ["text/uri-list"]
                    onEntered: function(drag) { app.adoptDrag(drag); drag.accepted = root.canDropOn(modelData.path); }
                    onExited: app.releaseDrag()
                    onDropped: function(drop) { drop.accept(Qt.CopyAction); root.dropOn(modelData.path); app.releaseDrag(); }
                    Rectangle {
                        anchors.fill: parent
                        visible: pinDropRow.containsDrag
                        radius: root.effectiveRadius
                        color: KappaTheme.tint10
                        border.width: 1
                        border.color: KappaTheme.sun
                    }
                }

                MouseArea {
                    id: pinMouse
                    anchors.fill: parent
                    z: -1
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        root.navigateRequested(modelData.path);
                        if (typeof app !== "undefined" && app) app.forceActiveFocus();
                    }
                }
            }
        }

        // 3. Espaçador fixo de 16px entre seções (Nó 36: 10x16)
        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: 16
        }

        // 4. Cabeçalho da Seção Dispositivos (Nó 126: 236x20)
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
                text: root.isPt ? "DISPOSITIVOS_" : "DEVICES_"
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

        // 5. Lista de Dispositivos (Sistema, Dados, Removíveis e KDE Connect)
        Repeater {
            model: root.devicesList

            delegate: Rectangle {
                id: devDelegate
                required property var modelData
                // Disco local montado: mostra o uso (barra + números) sob o nome
                readonly property bool hasUsage: modelData.total_bytes !== undefined && modelData.total_bytes > 0
                readonly property real usedFraction: hasUsage ? Math.min(1, modelData.used_bytes / modelData.total_bytes) : 0
                Layout.fillWidth: true
                Layout.preferredHeight: hasUsage ? 56 : 36
                radius: root.effectiveRadius
                color: {
                    if (root.currentPath === modelData.path) {
                        return KappaTheme.tint10
                    }
                    return devMouse.containsMouse ? KappaTheme.tint5 : "transparent"
                }

                Rectangle {
                    anchors.left: parent.left
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    width: 2
                    color: KappaTheme.sun
                    opacity: root.currentPath === modelData.path ? 1 : 0
                    Behavior on opacity { NumberAnimation { duration: Motion.select; easing.type: Motion.easeOut } }
                }

                scale: devMouse.pressed ? Motion.pressScale : 1
                Behavior on scale { NumberAnimation { duration: Motion.press; easing.type: Motion.easeOut } }
                Behavior on color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }
                Behavior on border.color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }


                // Soltar arquivos do Kappa aqui: pergunta se copia ou move para esta pasta
                DropArea {
                    id: devDrop
                    z: 5
                    anchors.fill: parent
                    keys: ["text/uri-list"]
                    enabled: !modelData.is_network && modelData.is_mounted
                    onEntered: function(drag) { app.adoptDrag(drag); drag.accepted = root.canDropOn(modelData.path); }
                    onExited: app.releaseDrag()
                    onDropped: function(drop) { drop.accept(Qt.CopyAction); root.dropOn(modelData.path); app.releaseDrag(); }
                    Rectangle {
                        anchors.fill: parent
                        visible: devDrop.containsDrag
                        radius: root.effectiveRadius
                        color: KappaTheme.tint10
                        border.width: 1
                        border.color: KappaTheme.sun
                    }
                }

                MouseArea {
                    id: devMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        if (typeof app !== "undefined" && app) app.forceActiveFocus();
                        if (modelData.is_network) {
                            root.kdeDeviceClicked(modelData)
                        } else if (modelData.device_block && !modelData.is_mounted) {
                            root.deviceMountRequested(modelData)
                        } else {
                            root.navigateRequested(modelData.path)
                        }
                    }
                    onDoubleClicked: {
                        if (modelData.is_network && modelData.path) {
                            root.navigateRequested(modelData.path)
                        }
                    }
                }

                // Uso do disco: barra fina e "usado / total · %"
                ColumnLayout {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    anchors.leftMargin: 12
                    anchors.rightMargin: 12
                    anchors.bottomMargin: 8
                    spacing: 4
                    visible: devDelegate.hasUsage

                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 4
                        radius: Math.min(2, root.effectiveRadius)
                        color: KappaTheme.line

                        Rectangle {
                            anchors.left: parent.left
                            anchors.top: parent.top
                            anchors.bottom: parent.bottom
                            width: Math.max(devDelegate.usedFraction > 0 ? 2 : 0, parent.width * devDelegate.usedFraction)
                            radius: parent.radius
                            color: devDelegate.usedFraction >= 0.9 ? KappaTheme.sun : KappaTheme.inkDim
                        }
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 6

                        Text {
                            textFormat: Text.PlainText
                            Layout.fillWidth: true
                            text: devDelegate.hasUsage ? (root.formatBytes(devDelegate.modelData.used_bytes) + " / " + root.formatBytes(devDelegate.modelData.total_bytes)) : ""
                            font.family: Tokens.mono
                            font.pixelSize: 10
                            color: KappaTheme.inkFaint
                            elide: Text.ElideRight
                        }

                        Text {
                            textFormat: Text.PlainText
                            text: Math.round(devDelegate.usedFraction * 100) + "%"
                            font.family: Tokens.mono
                            font.pixelSize: 10
                            color: devDelegate.usedFraction >= 0.9 ? KappaTheme.sun : KappaTheme.inkDim
                        }
                    }
                }

                RowLayout {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    height: 36
                    anchors.leftMargin: 12
                    anchors.rightMargin: 12
                    spacing: 12

                    // Ícone correspondente (Nó 2466 para USB, Nó 2470 para celular)
                    Text {
                        textFormat: Text.PlainText
                        text: {
                            if (modelData.is_network || modelData.icon_name === "phone") {
                                return "󰄡"
                            }
                            if (modelData.is_removable || modelData.icon_name === "usb") {
                                return "󱊞"
                            }
                            return "󰋊"
                        }
                        font.family: Tokens.mono
                        font.pixelSize: 14
                        color: root.currentPath === modelData.path ? KappaTheme.sun : KappaTheme.inkDim
                    }

                    // Nome e Detalhe de armazenamento (ex: "Kingston · 64 GB", "POCO X7 Pro")
                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        text: {
                            if (modelData.is_network) {
                                return modelData.label
                            }
                            if (modelData.detail) {
                                return modelData.label + " · " + modelData.detail
                            }
                            return modelData.label
                        }
                        font.family: Tokens.ui
                        font.pixelSize: 13
                        color: root.currentPath === modelData.path ? KappaTheme.ink : KappaTheme.inkDim
                        elide: Text.ElideRight
                    }

                    // Botão Ejetar para pendrives USB removíveis (Nó 2468: 10x9)
                    Rectangle {
                        implicitWidth: 20
                        implicitHeight: 20
                        radius: root.effectiveRadius
                        color: ejectMouse.containsMouse ? KappaTheme.tint10 : "transparent"
                        visible: modelData.is_removable
                        z: 10

                        Text {
                            textFormat: Text.PlainText
                            anchors.centerIn: parent
                            text: "⏏"
                            font.family: Tokens.mono
                            font.pixelSize: 12
                            color: ejectMouse.containsMouse ? KappaTheme.sun : KappaTheme.inkFaint
                        }

                        scale: ejectMouse.pressed ? Motion.pressScale : 1
                        Behavior on scale { NumberAnimation { duration: Motion.press; easing.type: Motion.easeOut } }
                        Behavior on color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }
                        MouseArea {
                            id: ejectMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                root.deviceEjectRequested(modelData.device_block || modelData.path);
                            }
                        }
                    }

                    // Placa retangular KDE para dispositivos conectados (Nó 153 / 2472: 35x16)
                    Rectangle {
                        implicitWidth: 35
                        implicitHeight: 16
                        radius: root.effectiveRadius
                        color: "transparent"
                        border.width: 1
                        border.color: KappaTheme.lineStrong
                        visible: modelData.is_network

                        Text {
                            textFormat: Text.PlainText
                            anchors.centerIn: parent
                            text: "KDE"
                            font.family: Tokens.mono
                            font.pixelSize: 9
                            font.bold: true
                            color: KappaTheme.sun
                        }
                    }
                }
            }
        }

        // 5a. Celulares MTP (libmtp): aparecem quando há aparelho ligado em modo transferência
        Repeater {
            model: root.mtpList

            delegate: Rectangle {
                id: mtpDelegate
                required property var modelData
                readonly property string label: modelData.name || modelData.model || modelData.manufacturer || (root.isPt ? "Dispositivo MTP" : "MTP device")
                readonly property bool isActive: root.activeMtpId !== "" && root.activeMtpId === modelData.id
                Layout.fillWidth: true
                Layout.preferredHeight: 36
                radius: root.effectiveRadius
                color: isActive ? KappaTheme.tint10 : (mtpMouse.containsMouse ? KappaTheme.tint5 : "transparent")

                // Marcador do lugar atual: mesma barra de 2px dos outros itens
                Rectangle {
                    anchors.left: parent.left
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    width: 2
                    color: KappaTheme.sun
                    opacity: mtpDelegate.isActive ? 1 : 0
                    Behavior on opacity { NumberAnimation { duration: Motion.select; easing.type: Motion.easeOut } }
                }

                scale: mtpMouse.pressed ? Motion.pressScale : 1
                Behavior on scale { NumberAnimation { duration: Motion.press; easing.type: Motion.easeOut } }
                Behavior on color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }
                Behavior on border.color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }



                MouseArea {
                    id: mtpMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        if (typeof app !== "undefined" && app) app.forceActiveFocus();
                        root.mtpClicked(mtpDelegate.modelData);
                    }
                }

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 12
                    anchors.rightMargin: 12
                    spacing: 8

                    Text {
                        textFormat: Text.PlainText
                        text: "󰕓"
                        font.family: Tokens.mono
                        font.pixelSize: 14
                        color: KappaTheme.inkDim
                    }

                    Text {
                        Layout.fillWidth: true
                        textFormat: Text.PlainText
                        text: mtpDelegate.label
                        elide: Text.ElideRight
                        font.family: Tokens.ui
                        font.pixelSize: 13
                        color: KappaTheme.ink
                    }

                    Rectangle {
                        Layout.preferredWidth: 35
                        Layout.preferredHeight: 16
                        radius: 3
                        color: "transparent"
                        border.width: 1
                        border.color: KappaTheme.sun

                        Text {
                            anchors.centerIn: parent
                            textFormat: Text.PlainText
                            text: "MTP"
                            font.family: Tokens.mono
                            font.pixelSize: 9
                            font.bold: true
                            color: KappaTheme.sun
                        }
                    }
                }
            }
        }

        // 5b. Nuvem (rclone): só aparece quando há remotes Google Drive / OneDrive configurados
        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: root.cloudList.length > 0 ? 16 : 0
            visible: root.cloudList.length > 0
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.preferredHeight: 20
            spacing: 8
            visible: root.cloudList.length > 0

            Text { textFormat: Text.PlainText; text: "//"; font.family: Tokens.mono; font.pixelSize: 11; color: KappaTheme.sun }
            Text {
                textFormat: Text.PlainText
                text: root.isPt ? "NUVEM_" : "CLOUD_"
                font.family: Tokens.ui
                font.pixelSize: 11
                font.bold: true
                color: KappaTheme.inkDim
            }
            Rectangle {
                Layout.fillWidth: true
                height: 1
                color: KappaTheme.line
                Rectangle { anchors.right: parent.right; anchors.top: parent.top; width: 1; height: 5; color: KappaTheme.lineStrong }
            }
        }

        // Delegate compartilhado por nuvem (rclone) e servidores SSH (sshfs): ambos são pastas montadas
        Component {
            id: remoteDelegate

            Rectangle {
                    id: cloudItem
                    required property var modelData
                    readonly property bool active: modelData.mounted && root.currentPath.indexOf(modelData.path) === 0
                    Layout.fillWidth: true
                    Layout.preferredHeight: 36
                    radius: root.effectiveRadius
                    color: active ? KappaTheme.tint10 : (cloudMouse.containsMouse ? KappaTheme.tint5 : "transparent")

                    Rectangle {
                        anchors.left: parent.left
                        anchors.top: parent.top
                        anchors.bottom: parent.bottom
                        width: 2
                        color: KappaTheme.sun
                        opacity: cloudItem.active ? 1 : 0
                        Behavior on opacity { NumberAnimation { duration: Motion.select; easing.type: Motion.easeOut } }
                    }

                    scale: cloudMouse.pressed ? Motion.pressScale : 1
                    Behavior on scale { NumberAnimation { duration: Motion.press; easing.type: Motion.easeOut } }
                    Behavior on color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }
                    Behavior on border.color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }



                    // Soltar arquivos do Kappa aqui: pergunta se copia ou move para esta pasta
                    DropArea {
                        id: cloudDrop
                        z: 5
                        anchors.fill: parent
                        keys: ["text/uri-list"]
                        enabled: modelData.mounted === true
                        onEntered: function(drag) { app.adoptDrag(drag); drag.accepted = root.canDropOn(modelData.path); }
                        onExited: app.releaseDrag()
                        onDropped: function(drop) { drop.accept(Qt.CopyAction); root.dropOn(modelData.path); app.releaseDrag(); }
                        Rectangle {
                            anchors.fill: parent
                            visible: cloudDrop.containsDrag
                            radius: root.effectiveRadius
                            color: KappaTheme.tint10
                            border.width: 1
                            border.color: KappaTheme.sun
                        }
                    }

                    MouseArea {
                        id: cloudMouse
                        anchors.fill: parent
                        z: -1
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            if (modelData.type === "ssh") root.sshClicked(modelData); else root.cloudClicked(modelData);
                            if (typeof app !== "undefined" && app) app.forceActiveFocus();
                        }
                    }

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 12
                        anchors.rightMargin: 12
                        spacing: 12

                        Text {
                            textFormat: Text.PlainText
                            text: modelData.type === "ssh" ? "󰣀" : "󰅟"
                            font.family: Tokens.mono
                            font.pixelSize: 14
                            color: cloudItem.active ? KappaTheme.sun : KappaTheme.inkDim
                        }
                        Text {
                            textFormat: Text.PlainText
                            Layout.fillWidth: true
                            text: (modelData.type === "ssh" ? root.sshBusy : root.cloudBusy) === modelData.name ? modelData.name + " …" : modelData.name
                            font.family: Tokens.ui
                            font.pixelSize: 13
                            color: cloudItem.active ? KappaTheme.ink : KappaTheme.inkDim
                            elide: Text.ElideRight
                        }

                        // Desmontar (só quando montado)
                        Rectangle {
                            implicitWidth: 20
                            implicitHeight: 20
                            radius: root.effectiveRadius
                            color: cloudEjectMouse.containsMouse ? KappaTheme.tint10 : "transparent"
                            visible: modelData.mounted
                            Text {
                                textFormat: Text.PlainText
                                anchors.centerIn: parent
                                text: "⏏"
                                font.family: Tokens.mono
                                font.pixelSize: 12
                                color: cloudEjectMouse.containsMouse ? KappaTheme.sun : KappaTheme.inkFaint
                            }
                            scale: cloudEjectMouse.pressed ? Motion.pressScale : 1
                            Behavior on scale { NumberAnimation { duration: Motion.press; easing.type: Motion.easeOut } }
                            Behavior on color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }
                            MouseArea {
                                id: cloudEjectMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: { if (modelData.type === "ssh") root.sshUnmountRequested(modelData.name); else root.cloudUnmountRequested(modelData.name); }
                            }
                        }

                        // Esquecer o servidor salvo (só ssh e desmontado)
                        Rectangle {
                            implicitWidth: 20
                            implicitHeight: 20
                            radius: root.effectiveRadius
                            color: sshForgetMouse.containsMouse ? KappaTheme.tint10 : "transparent"
                            visible: modelData.type === "ssh" && !modelData.mounted
                            Text {
                                textFormat: Text.PlainText
                                anchors.centerIn: parent
                                text: "✕"
                                font.family: Tokens.mono
                                font.pixelSize: 11
                                color: sshForgetMouse.containsMouse ? KappaTheme.sun : KappaTheme.inkFaint
                            }
                            scale: sshForgetMouse.pressed ? Motion.pressScale : 1
                            Behavior on scale { NumberAnimation { duration: Motion.press; easing.type: Motion.easeOut } }
                            Behavior on color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }
                            MouseArea {
                                id: sshForgetMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.sshForgetRequested(modelData.name)
                            }
                        }

                        Rectangle {
                            implicitWidth: cloudKind.implicitWidth + 10
                            implicitHeight: 16
                            radius: root.effectiveRadius
                            color: "transparent"
                            border.width: 1
                            border.color: KappaTheme.lineStrong
                            Text {
                                id: cloudKind
                                textFormat: Text.PlainText
                                anchors.centerIn: parent
                                text: modelData.type === "ssh" ? "SFTP" : (modelData.type === "onedrive" ? "ONEDRIVE" : "DRIVE")
                                font.family: Tokens.mono
                                font.pixelSize: 9
                                font.bold: true
                                color: KappaTheme.sun
                            }
                        }
                    }
                }
        }

        Repeater {
            model: root.cloudList
            delegate: remoteDelegate
        }

        // 5c. Servidores SSH (sshfs): só aparece com o sshfs instalado; o + conecta a um novo
        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: root.sshAvailable ? 16 : 0
            visible: root.sshAvailable
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.preferredHeight: 20
            spacing: 8
            visible: root.sshAvailable

            Text { textFormat: Text.PlainText; text: "//"; font.family: Tokens.mono; font.pixelSize: 11; color: KappaTheme.sun }
            Text {
                textFormat: Text.PlainText
                text: root.isPt ? "SERVIDORES_" : "SERVERS_"
                font.family: Tokens.ui
                font.pixelSize: 11
                font.bold: true
                color: KappaTheme.inkDim
            }
            Rectangle {
                Layout.fillWidth: true
                height: 1
                color: KappaTheme.line
                Rectangle { anchors.right: parent.right; anchors.top: parent.top; width: 1; height: 5; color: KappaTheme.lineStrong }
            }
            Rectangle {
                implicitWidth: 20
                implicitHeight: 20
                radius: root.effectiveRadius
                color: sshAddMouse.containsMouse ? KappaTheme.tint10 : "transparent"
                Text {
                    textFormat: Text.PlainText
                    anchors.centerIn: parent
                    text: "+"
                    font.family: Tokens.mono
                    font.pixelSize: 14
                    color: sshAddMouse.containsMouse ? KappaTheme.sun : KappaTheme.inkDim
                }
                scale: sshAddMouse.pressed ? Motion.pressScale : 1
                Behavior on scale { NumberAnimation { duration: Motion.press; easing.type: Motion.easeOut } }
                Behavior on color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }
                MouseArea {
                    id: sshAddMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.sshConnectRequested()
                }
            }
        }

        Repeater {
            model: root.sshList
            delegate: remoteDelegate
        }
    }
    }

    // Indicador de rolagem: só quando as seções não cabem
    Rectangle {
        visible: scroller.interactive
        anchors.right: parent.right
        anchors.rightMargin: 4
        y: scroller.y + scroller.visibleArea.yPosition * scroller.height
        width: 3
        height: scroller.visibleArea.heightRatio * scroller.height
        radius: Math.min(width / 2, root.effectiveRadius)
        color: KappaTheme.lineStrong
    }

    // 7. Marginalia oficial do design: PixelWave + 00 // KAPPA + ////// (Nó 132: 236x20)
    Rectangle {
        id: marginalia
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.leftMargin: 16
        anchors.rightMargin: 16
        anchors.bottomMargin: 24
        height: 20
        color: "transparent"

        RowLayout {
            anchors.fill: parent
            spacing: 8

            PixelGlyphs.PixelWave {
                glyphColor: KappaTheme.sun
            }

            Rectangle {
                implicitWidth: marginaliaText.implicitWidth + 10
                implicitHeight: 18
                radius: root.effectiveRadius
                color: "transparent"
                border.width: 1
                border.color: KappaTheme.line

                Text {
                    textFormat: Text.PlainText
                    id: marginaliaText
                    anchors.centerIn: parent
                    text: "00 // KAPPA"
                    font.family: Tokens.mono
                    font.pixelSize: 9
                    color: KappaTheme.inkFaint
                }
            }

            Text {
                textFormat: Text.PlainText
                text: "//////"
                font.family: Tokens.mono
                font.pixelSize: 10
                color: KappaTheme.inkFaint
            }
        }
    }

    // Linha divisória vertical
    Rectangle {
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        width: 1
        color: KappaTheme.line
    }
}
