pragma Singleton

import QtQuick
import Quickshell

// Tempos e curvas de animação do Kappa. KAPPA_REDUCED_MOTION=1 zera tudo (acessibilidade).
Singleton {
    readonly property bool reduced: Quickshell.env("KAPPA_REDUCED_MOTION") === "1"
    function ms(v) { return reduced ? 0 : v; }

    readonly property int hover: ms(120)     // cor/fundo no hover
    readonly property int press: ms(90)      // escala ao clicar
    readonly property int select: ms(90)     // deslize da seleção
    readonly property int menu: ms(140)      // menus e submenus
    readonly property int modal: ms(180)     // fundo e cartão de modal
    readonly property int split: ms(260)     // abrir/fechar split
    readonly property int focusLine: ms(160) // linha ativa do painel
    readonly property int stagger: reduced ? 0 : 12   // cascata por item
    readonly property int staggerMax: 24              // só os primeiros itens entram em cascata
    readonly property real pressScale: reduced ? 1.0 : 0.97
    readonly property real menuFromScale: reduced ? 1.0 : 0.96

    readonly property int easeOut: Easing.OutCubic
    readonly property int easeEmph: Easing.OutExpo
}
