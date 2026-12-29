import QtQuick
import QtQuick.Layouts
import QtQuick.Effects
import Quickshell.Io
import "Kappa/Ui/Singletons"

// Modal de renomeação em lote (modelo DeleteModal, largura 640)
Item {
    id: root
    visible: false
    focus: visible

    property var paths: []
    property string backendBin: ""

    signal applied(var renamed)
    signal canceled()

    readonly property bool isPt: (typeof app !== "undefined" && app && app.isPt !== undefined) ? app.isPt : I18n.lang.startsWith("pt")
    readonly property int effectiveRadius: (typeof app !== "undefined" && app && app.systemRadius !== undefined) ? app.systemRadius : Tokens.radius

    property string mode: "replace"       // "replace" | "number" | "case" | "ext"
    property bool useRegex: false
    property string caseMode: "lower"     // "lower" | "upper" | "title"

    property var previewItems: []
    property string planError: ""
    property string applyError: ""
    property bool planning: false
    property bool applying: false

    readonly property var stats: {
        var renameN = 0;
        var problemN = 0;
        for (var i = 0; i < root.previewItems.length; i++) {
            var st = root.previewItems[i].status;
            if (st === "ok") renameN++;
            else if (st === "invalid" || st === "duplicate" || st === "exists") problemN++;
        }
        return { rename: renameN, problem: problemN };
    }

    readonly property var visiblePreview: root.previewItems.length > 300 ? root.previewItems.slice(0, 300) : root.previewItems
    readonly property bool canApply: root.stats.rename > 0 && root.stats.problem === 0 && root.planError === "" && !root.planning && !root.applying

    function open() {
        root.planError = "";
        root.applyError = "";
        root.previewItems = [];
        root.visible = true;
        root.forceActiveFocus();
        root.schedulePlan();
    }

    function close() {
        planTimer.stop();
        if (planProc.running) planProc.running = false;
        root.visible = false;
    }

    function baseName(p) {
        if (!p) return "";
        var idx = p.lastIndexOf("/");
        return idx >= 0 ? p.slice(idx + 1) : p;
    }

    function statusReason(st) {
        if (st === "invalid") return root.isPt ? "inválido" : "invalid";
        if (st === "duplicate") return root.isPt ? "duplicado" : "duplicate";
        if (st === "exists") return root.isPt ? "já existe" : "exists";
        return "";
    }

    function buildSpecJson() {
        var startNum = parseInt(startInput.text, 10);
        if (isNaN(startNum) || startNum < 0) startNum = 1;
        return JSON.stringify({
            mode: root.mode,
            find: findInput.text,
            replace: replaceInput.text,
            regex: root.useRegex,
            pattern: patternInput.text,
            start: startNum,
            "case": root.caseMode,
            ext: extInput.text
        });
    }

    function schedulePlan() {
        root.applyError = "";
        if (!root.visible || !root.backendBin || !root.paths || root.paths.length === 0) {
            root.previewItems = [];
            return;
        }
        planTimer.restart();
    }

    function runPlan() {
        if (!root.visible || !root.backendBin || !root.paths || root.paths.length === 0) return;
        if (planProc.running) planProc.running = false;
        var cmd = [root.backendBin, "--batch-rename-plan", root.buildSpecJson()];
        for (var i = 0; i < root.paths.length; i++) cmd.push(root.paths[i]);
        root.planning = true;
        root.planError = "";
        planProc.command = cmd;
        planProc.running = true;
    }

    function tryApply() {
        if (!root.canApply || !root.backendBin) return;
        var pairs = [];
        for (var i = 0; i < root.previewItems.length; i++) {
            var it = root.previewItems[i];
            pairs.push({ from: it.from, to_name: it.to_name });
        }
        root.applying = true;
        root.applyError = "";
        applyProc.command = [root.backendBin, "--batch-rename-apply", JSON.stringify(pairs)];
        applyProc.running = true;
    }

    onPathsChanged: {
        if (root.visible) root.schedulePlan();
    }
    onModeChanged: root.schedulePlan()
    onUseRegexChanged: root.schedulePlan()
    onCaseModeChanged: root.schedulePlan()

    Timer {
        id: planTimer
        interval: 150
        repeat: false
        onTriggered: root.runPlan()
    }

    Process {
        id: planProc
        stdout: StdioCollector {
            onStreamFinished: {
                root.planning = false;
                try {
                    var res = JSON.parse(this.text || "{}");
                    if (res.ok) {
                        root.planError = "";
                        root.previewItems = res.items || [];
                    } else {
                        root.previewItems = [];
                        root.planError = res.error || (root.isPt ? "Erro ao calcular prévia" : "Failed to compute preview");
                    }
                } catch (e) {
                    root.previewItems = [];
                    root.planError = root.isPt ? "Resposta inválida do backend" : "Invalid backend response";
                }
            }
        }
    }

    Process {
        id: applyProc
        stdout: StdioCollector {
            onStreamFinished: {
                root.applying = false;
                try {
                    var res = JSON.parse(this.text || "{}");
                    if (res.ok) {
                        root.applyError = "";
                        root.visible = false;
                        root.applied(res.renamed || []);
                    } else {
                        root.applyError = res.error || (root.isPt ? "Falha ao renomear" : "Rename failed");
                    }
                } catch (e) {
                    root.applyError = root.isPt ? "Resposta inválida do backend" : "Invalid backend response";
                }
            }
        }
    }

    Keys.onPressed: function(event) {
        if (event.key === Qt.Key_Escape) {
            root.canceled();
            event.accepted = true;
        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            root.tryApply();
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
            onClicked: root.canceled()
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
        width: 640
        height: Math.min(parent.height - 64, 600)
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
                Rectangle { width: 7; height: 1; color: KappaTheme.sun; y: parent.atBottom ? 6 : 0 }
                Rectangle { width: 1; height: 7; color: KappaTheme.sun; x: parent.atRight ? 6 : 0 }
            }
        }

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: 24
            spacing: 14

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
                        text: "名"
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
                        Text { textFormat: Text.PlainText; text: "//"; font.family: Tokens.mono; font.pixelSize: 11; color: KappaTheme.inkDim }
                        Text {
                            textFormat: Text.PlainText
                            text: root.isPt ? "RENOMEAR EM LOTE_" : "BATCH RENAME_"
                            font.family: Tokens.ui
                            font.pixelSize: 11
                            font.weight: Font.Medium
                            font.letterSpacing: 2.2
                            color: KappaTheme.sun
                        }
                    }
                    Text {
                        textFormat: Text.PlainText
                        text: root.isPt
                              ? (root.paths.length + " itens selecionados")
                              : (root.paths.length + " items selected")
                        font.family: Tokens.display
                        font.pixelSize: 20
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

            // Abas de modo (chips)
            RowLayout {
                Layout.fillWidth: true
                spacing: 6

                Repeater {
                    model: [
                        { id: "replace", pt: "Substituir", en: "Replace" },
                        { id: "number", pt: "Numerar", en: "Number" },
                        { id: "case", pt: "Maiúsc./minúsc.", en: "Case" },
                        { id: "ext", pt: "Extensão", en: "Extension" }
                    ]
                    delegate: Rectangle {
                        required property var modelData
                        readonly property bool selected: root.mode === modelData.id
                        implicitWidth: chipLabel.implicitWidth + 24
                        implicitHeight: 28
                        radius: Math.max(0, root.effectiveRadius - 1)
                        color: selected ? KappaTheme.sun : (chipMouse.containsMouse ? KappaTheme.tint10 : KappaTheme.paper)
                        border.width: 1
                        border.color: selected ? KappaTheme.sun : KappaTheme.line
                        Behavior on color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }

                        Text {
                            id: chipLabel
                            textFormat: Text.PlainText
                            anchors.centerIn: parent
                            text: root.isPt ? modelData.pt : modelData.en
                            font.family: Tokens.ui
                            font.pixelSize: 12
                            font.weight: selected ? Font.DemiBold : Font.Normal
                            color: selected ? KappaTheme.inkOnBone : KappaTheme.inkDim
                        }

                        MouseArea {
                            id: chipMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.mode = modelData.id
                        }
                    }
                }

                Item { Layout.fillWidth: true }
            }

            // Campos do modo: Substituir
            ColumnLayout {
                Layout.fillWidth: true
                visible: root.mode === "replace"
                spacing: 8

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 10

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 4
                        Text {
                            textFormat: Text.PlainText
                            text: root.isPt ? "PROCURAR" : "FIND"
                            font.family: Tokens.mono
                            font.pixelSize: 10
                            color: KappaTheme.inkDim
                        }
                        Rectangle {
                            Layout.fillWidth: true
                            height: 34
                            radius: Math.max(0, root.effectiveRadius - 2)
                            color: KappaTheme.paper
                            border.width: 1
                            border.color: findInput.activeFocus ? KappaTheme.sun : KappaTheme.line

                            TextInput {
                                id: findInput
                                anchors.fill: parent
                                anchors.leftMargin: 10
                                anchors.rightMargin: 10
                                verticalAlignment: TextInput.AlignVCenter
                                color: KappaTheme.ink
                                selectionColor: KappaTheme.sun
                                selectedTextColor: KappaTheme.inkOnBone
                                selectByMouse: true
                                font.family: Tokens.mono
                                font.pixelSize: 12
                                clip: true
                                onTextChanged: root.schedulePlan()
                                Keys.onReturnPressed: root.tryApply()
                                Keys.onEnterPressed: root.tryApply()
                                Keys.onEscapePressed: root.canceled()
                            }
                        }
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 4
                        Text {
                            textFormat: Text.PlainText
                            text: root.isPt ? "SUBSTITUIR POR" : "REPLACE WITH"
                            font.family: Tokens.mono
                            font.pixelSize: 10
                            color: KappaTheme.inkDim
                        }
                        Rectangle {
                            Layout.fillWidth: true
                            height: 34
                            radius: Math.max(0, root.effectiveRadius - 2)
                            color: KappaTheme.paper
                            border.width: 1
                            border.color: replaceInput.activeFocus ? KappaTheme.sun : KappaTheme.line

                            TextInput {
                                id: replaceInput
                                anchors.fill: parent
                                anchors.leftMargin: 10
                                anchors.rightMargin: 10
                                verticalAlignment: TextInput.AlignVCenter
                                color: KappaTheme.ink
                                selectionColor: KappaTheme.sun
                                selectedTextColor: KappaTheme.inkOnBone
                                selectByMouse: true
                                font.family: Tokens.mono
                                font.pixelSize: 12
                                clip: true
                                onTextChanged: root.schedulePlan()
                                Keys.onReturnPressed: root.tryApply()
                                Keys.onEnterPressed: root.tryApply()
                                Keys.onEscapePressed: root.canceled()
                            }
                        }
                    }
                }

                RowLayout {
                    spacing: 8
                    Rectangle {
                        Layout.preferredWidth: 16
                        Layout.preferredHeight: 16
                        radius: 4
                        color: "transparent"
                        border.width: 1.5
                        border.color: root.useRegex ? KappaTheme.sun : KappaTheme.lineStrong

                        Text {
                            textFormat: Text.PlainText
                            anchors.centerIn: parent
                            visible: root.useRegex
                            text: "✓"
                            font.pixelSize: 11
                            color: KappaTheme.sun
                        }
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.useRegex = !root.useRegex
                        }
                    }
                    Text {
                        textFormat: Text.PlainText
                        text: root.isPt ? "Expressão regular" : "Regular expression"
                        font.family: Tokens.ui
                        font.pixelSize: 12
                        color: KappaTheme.ink

                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.useRegex = !root.useRegex
                        }
                    }
                }
            }

            // Campos do modo: Numerar
            RowLayout {
                Layout.fillWidth: true
                visible: root.mode === "number"
                spacing: 10

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 4
                    Text {
                        textFormat: Text.PlainText
                        text: root.isPt ? "PADRÃO (### = número · {name} = nome original)" : "PATTERN (### = number · {name} = original name)"
                        font.family: Tokens.mono
                        font.pixelSize: 10
                        color: KappaTheme.inkDim
                    }
                    Rectangle {
                        Layout.fillWidth: true
                        height: 34
                        radius: Math.max(0, root.effectiveRadius - 2)
                        color: KappaTheme.paper
                        border.width: 1
                        border.color: patternInput.activeFocus ? KappaTheme.sun : KappaTheme.line

                        TextInput {
                            id: patternInput
                            anchors.fill: parent
                            anchors.leftMargin: 10
                            anchors.rightMargin: 10
                            verticalAlignment: TextInput.AlignVCenter
                            text: root.isPt ? "Foto-###" : "Photo-###"
                            color: KappaTheme.ink
                            selectionColor: KappaTheme.sun
                            selectedTextColor: KappaTheme.inkOnBone
                            selectByMouse: true
                            font.family: Tokens.mono
                            font.pixelSize: 12
                            clip: true
                            onTextChanged: root.schedulePlan()
                            Keys.onReturnPressed: root.tryApply()
                            Keys.onEnterPressed: root.tryApply()
                            Keys.onEscapePressed: root.canceled()
                        }
                    }
                }

                ColumnLayout {
                    Layout.preferredWidth: 110
                    spacing: 4
                    Text {
                        textFormat: Text.PlainText
                        text: root.isPt ? "INÍCIO" : "START"
                        font.family: Tokens.mono
                        font.pixelSize: 10
                        color: KappaTheme.inkDim
                    }
                    Rectangle {
                        Layout.fillWidth: true
                        height: 34
                        radius: Math.max(0, root.effectiveRadius - 2)
                        color: KappaTheme.paper
                        border.width: 1
                        border.color: startInput.activeFocus ? KappaTheme.sun : KappaTheme.line

                        TextInput {
                            id: startInput
                            anchors.fill: parent
                            anchors.leftMargin: 10
                            anchors.rightMargin: 10
                            verticalAlignment: TextInput.AlignVCenter
                            text: "1"
                            validator: IntValidator { bottom: 0; top: 9999999 }
                            color: KappaTheme.ink
                            selectionColor: KappaTheme.sun
                            selectedTextColor: KappaTheme.inkOnBone
                            selectByMouse: true
                            font.family: Tokens.mono
                            font.pixelSize: 12
                            clip: true
                            onTextChanged: root.schedulePlan()
                            Keys.onReturnPressed: root.tryApply()
                            Keys.onEnterPressed: root.tryApply()
                            Keys.onEscapePressed: root.canceled()
                        }
                    }
                }
            }

            // Campos do modo: Maiúsculas / minúsculas
            RowLayout {
                Layout.fillWidth: true
                visible: root.mode === "case"
                spacing: 8

                Repeater {
                    model: [
                        { id: "lower", pt: "minúsculas", en: "lowercase" },
                        { id: "upper", pt: "MAIÚSCULAS", en: "UPPERCASE" },
                        { id: "title", pt: "Título", en: "Title Case" }
                    ]
                    delegate: Rectangle {
                        required property var modelData
                        readonly property bool selected: root.caseMode === modelData.id
                        implicitWidth: caseText.implicitWidth + 24
                        implicitHeight: 30
                        radius: Math.max(0, root.effectiveRadius - 2)
                        color: selected ? KappaTheme.tint16 : (caseMouse.containsMouse ? KappaTheme.tint10 : KappaTheme.paper)
                        border.width: 1
                        border.color: selected ? KappaTheme.sun : KappaTheme.line

                        Text {
                            id: caseText
                            textFormat: Text.PlainText
                            anchors.centerIn: parent
                            text: root.isPt ? modelData.pt : modelData.en
                            font.family: Tokens.mono
                            font.pixelSize: 12
                            color: selected ? KappaTheme.ink : KappaTheme.inkDim
                        }

                        MouseArea {
                            id: caseMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.caseMode = modelData.id
                        }
                    }
                }
                Item { Layout.fillWidth: true }
            }

            // Campos do modo: Extensão
            ColumnLayout {
                Layout.fillWidth: true
                visible: root.mode === "ext"
                spacing: 4
                Text {
                    textFormat: Text.PlainText
                    text: root.isPt ? "NOVA EXTENSÃO (vazio remove a extensão)" : "NEW EXTENSION (empty removes extension)"
                    font.family: Tokens.mono
                    font.pixelSize: 10
                    color: KappaTheme.inkDim
                }
                Rectangle {
                    Layout.fillWidth: true
                    height: 34
                    radius: Math.max(0, root.effectiveRadius - 2)
                    color: KappaTheme.paper
                    border.width: 1
                    border.color: extInput.activeFocus ? KappaTheme.sun : KappaTheme.line

                    TextInput {
                        id: extInput
                        anchors.fill: parent
                        anchors.leftMargin: 10
                        anchors.rightMargin: 10
                        verticalAlignment: TextInput.AlignVCenter
                        color: KappaTheme.ink
                        selectionColor: KappaTheme.sun
                        selectedTextColor: KappaTheme.inkOnBone
                        selectByMouse: true
                        font.family: Tokens.mono
                        font.pixelSize: 12
                        clip: true
                        onTextChanged: root.schedulePlan()
                        Keys.onReturnPressed: root.tryApply()
                        Keys.onEnterPressed: root.tryApply()
                        Keys.onEscapePressed: root.canceled()

                        Text {
                            textFormat: Text.PlainText
                            anchors.verticalCenter: parent.verticalCenter
                            visible: extInput.text === ""
                            text: "jpg"
                            font: extInput.font
                            color: KappaTheme.inkFaint
                        }
                    }
                }
            }

            // Mensagem de erro de plano/aplicação
            Text {
                textFormat: Text.PlainText
                Layout.fillWidth: true
                visible: root.planError !== "" || root.applyError !== ""
                wrapMode: Text.WordWrap
                text: root.applyError !== "" ? root.applyError : root.planError
                font.family: Tokens.mono
                font.pixelSize: 11
                color: KappaTheme.sun
            }

            // Tabela de prévia (até 300 linhas visíveis)
            Rectangle {
                Layout.fillWidth: true
                Layout.fillHeight: true
                radius: Math.max(0, root.effectiveRadius - 2)
                color: KappaTheme.paper
                border.width: 1
                border.color: KappaTheme.line
                clip: true

                ListView {
                    id: previewList
                    anchors.fill: parent
                    anchors.margins: 4
                    clip: true
                    model: root.visiblePreview
                    delegate: Rectangle {
                        required property var modelData
                        required property int index
                        readonly property string st: modelData.status || "same"
                        readonly property bool hasProblem: st === "invalid" || st === "duplicate" || st === "exists"
                        width: previewList.width
                        height: 28
                        color: index % 2 === 1 ? KappaTheme.tint5 : "transparent"

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 10
                            anchors.rightMargin: 10
                            spacing: 8

                            Text {
                                textFormat: Text.PlainText
                                Layout.fillWidth: true
                                Layout.preferredWidth: 1
                                text: root.baseName(modelData.from)
                                elide: Text.ElideMiddle
                                font.family: Tokens.mono
                                font.pixelSize: 12
                                color: KappaTheme.inkDim
                            }

                            Text {
                                textFormat: Text.PlainText
                                text: "→"
                                font.family: Tokens.mono
                                font.pixelSize: 12
                                color: KappaTheme.inkFaint
                            }

                            Text {
                                textFormat: Text.PlainText
                                Layout.fillWidth: true
                                Layout.preferredWidth: 1.2
                                text: modelData.to_name || ""
                                elide: Text.ElideMiddle
                                font.family: Tokens.mono
                                font.pixelSize: 12
                                color: hasProblem ? KappaTheme.sun : (st === "same" ? KappaTheme.inkFaint : KappaTheme.ink)
                            }

                            Text {
                                textFormat: Text.PlainText
                                visible: hasProblem
                                text: root.statusReason(st)
                                font.family: Tokens.mono
                                font.pixelSize: 11
                                color: KappaTheme.sun
                            }
                        }
                    }

                    Text {
                        textFormat: Text.PlainText
                        anchors.centerIn: parent
                        visible: root.previewItems.length === 0 && root.planError === ""
                        text: root.planning
                              ? (root.isPt ? "Calculando prévia…" : "Computing preview…")
                              : (root.isPt ? "Nenhum item na prévia" : "No items in preview")
                        font.family: Tokens.mono
                        font.pixelSize: 12
                        color: KappaTheme.inkFaint
                    }
                }
            }

            Rectangle {
                Layout.fillWidth: true
                height: 1
                color: KappaTheme.line
            }

            // Rodapé
            RowLayout {
                Layout.fillWidth: true
                spacing: 8

                Text {
                    textFormat: Text.PlainText
                    text: root.isPt
                          ? (root.stats.rename + " serão renomeados · " + root.stats.problem + " com problema")
                          : (root.stats.rename + " to rename · " + root.stats.problem + " with issues")
                    font.family: Tokens.mono
                    font.pixelSize: 12
                    color: root.stats.problem > 0 ? KappaTheme.sun : KappaTheme.inkDim
                }

                Item { Layout.fillWidth: true }

                Rectangle {
                    implicitWidth: 88
                    implicitHeight: 30
                    radius: root.effectiveRadius
                    color: cancelArea.containsMouse ? KappaTheme.tint10 : "transparent"
                    border.width: 1
                    border.color: KappaTheme.line
                    scale: cancelArea.pressed ? Motion.pressScale : 1
                    Behavior on color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }
                    Behavior on scale { NumberAnimation { duration: Motion.press; easing.type: Motion.easeOut } }

                    Text {
                        textFormat: Text.PlainText
                        anchors.centerIn: parent
                        text: root.isPt ? "Cancelar" : "Cancel"
                        font.family: Tokens.ui
                        font.pixelSize: 12
                        color: KappaTheme.inkDim
                    }
                    MouseArea {
                        id: cancelArea
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.canceled()
                    }
                }

                Rectangle {
                    implicitWidth: applyLabel.implicitWidth + 36
                    implicitHeight: 30
                    radius: root.effectiveRadius
                    color: KappaTheme.sun
                    opacity: root.canApply ? 1.0 : 0.4
                    scale: applyArea.pressed ? Motion.pressScale : 1
                    Behavior on color { ColorAnimation { duration: Motion.hover; easing.type: Motion.easeOut } }
                    Behavior on scale { NumberAnimation { duration: Motion.press; easing.type: Motion.easeOut } }

                    Text {
                        id: applyLabel
                        textFormat: Text.PlainText
                        anchors.centerIn: parent
                        text: root.isPt
                              ? ("Renomear " + root.stats.rename)
                              : ("Rename " + root.stats.rename)
                        font.family: Tokens.ui
                        font.pixelSize: 12
                        font.bold: true
                        color: KappaTheme.inkOnBone
                    }
                    MouseArea {
                        id: applyArea
                        anchors.fill: parent
                        enabled: root.canApply
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.tryApply()
                    }
                }
            }
        }
    }
}
