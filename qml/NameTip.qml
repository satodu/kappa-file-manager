import QtQuick
import QtQuick.Controls
import "Kappa/Ui/Singletons"

// Dica com o nome inteiro quando o texto foi cortado (elide); aparece após uma pausa do ponteiro
ToolTip {
    id: tip
    property bool shown: false
    visible: shown && text !== ""
    delay: 450
    timeout: -1
    padding: 8
    font.family: Tokens.ui
    font.pixelSize: 12
    contentItem: Text {
        textFormat: Text.PlainText
        text: tip.text
        font: tip.font
        color: KappaTheme.ink
        wrapMode: Text.WrapAnywhere
        width: Math.min(implicitWidth, 420)
    }
    background: Rectangle {
        color: KappaTheme.paperLift
        border.width: 1
        border.color: KappaTheme.lineStrong
        radius: (typeof app !== "undefined" && app && app.systemRadius !== undefined) ? app.systemRadius : Tokens.radius
    }
    enter: Transition { NumberAnimation { property: "opacity"; from: 0; to: 1; duration: 140; easing.type: Easing.OutCubic } }
    exit: Transition { NumberAnimation { property: "opacity"; from: 1; to: 0; duration: 90 } }
}
