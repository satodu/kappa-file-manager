# Kappa fora do Ryoku: o que falta para rodar em qualquer desktop

Anotação pessoal, não faz parte da release. Estado de referência: Kappa 0.1.6.

## Resumo

O Kappa só precisa do Ryoku por uma razão: o módulo QML `Ryoku.Ui.Singletons`, que vem do pacote `ryoku-desktop`
(`/usr/lib/qt6/qml/Ryoku/Ui/Singletons/`). No resto o código já é quase independente. Em um KDE (ou GNOME, Sway,
etc.) sem o Ryoku, o `ryoku-desktop` é a única coisa que impede de instalar e abrir.

## O que depende do Ryoku hoje

### 1. `Ryoku.Ui.Singletons` (o bloqueio de verdade)

26 arquivos QML fazem `import Ryoku.Ui.Singletons`, mas só dois singletons são usados: `Tokens` e `I18n`.

`Tokens` (propriedades que o Kappa lê):

| Grupo | Propriedades |
|---|---|
| Fontes | `display`, `ui`, `mono`, `jp` |
| Cores base | `ink`, `inkDim`, `inkFaint`, `inkOnBone`, `paper`, `paperLift`, `sun`, `sunDeep` |
| Linhas e véus | `line`, `lineSoft`, `lineStrong`, `tint5`, `tint10`, `tint16` |
| Outros | `radius`, `light` (tema claro), `px()` (escala de pixels) |

`I18n`: só `I18n.lang` (string como `pt_BR` ou `en`), usada em `isPt`.

### 2. `~/.config/ryoku/shell.json` (opcional, já tem fallback)

- `theme.attributes.sizing.radius_widget` define o raio das bordas (`App.qml`, `app.systemRadius`). Sem o arquivo cai em `Tokens.radius`.
- `language` define o idioma no backend (`src/core/entry.rs`, `src/core/places.rs`). Sem o arquivo cai em `LANG`. Isso já funciona fora do Ryoku.

### 3. Tema "seguir o Ryoku" (`KappaTheme.qml`)

No modo `follow` as cores vêm de `Tokens`. No modo `fixed` o Kappa usa a própria paleta (matugen) e quase não depende do Ryoku.
A fonte `source: "wallpaper"` usa a cor primária do Ryoku; fora dele precisa de outra origem (cor fixa `#rrggbb`).

### 4. Pacote

`packaging/aur/PKGBUILD` lista `ryoku-desktop` em `depends`. É o que o pacman reclama em um sistema limpo.

## O que fazer

1. **Criar um módulo próprio**, por exemplo `qml/Kappa/Ui/Singletons/` com `qmldir`, `Tokens.qml` e `I18n.qml`
   (singletons com `pragma Singleton`), expondo as mesmas propriedades da tabela acima, com valores padrão do Kappa.
   Trocar `import Ryoku.Ui.Singletons` por `import Kappa.Ui.Singletons` nos 26 arquivos (um `sed` resolve).
2. **Usar o Ryoku só se existir.** Dentro do `Tokens.qml` do Kappa, ler `~/.config/ryoku/shell.json` e, se houver, aplicar
   cores, fontes e raio de lá (e/ou importar o módulo do Ryoku por um `Loader` opcional). Sem o arquivo, usar a paleta padrão
   (a do modo `fixed`/matugen já existe em `KappaTheme.qml` e serve de base).
3. **`I18n.lang` pelo ambiente.** Usar `Qt.locale().name` ou a variável `LANG` quando o `shell.json` não existir.
4. **Tema `follow` sem Ryoku.** Em outro desktop, `follow` deve virar "paleta padrão do Kappa" (ou seguir o tema claro/escuro do
   sistema via `Qt.styleHints.colorScheme`). Revisar o texto do diálogo de Aparência, que cita o Ryoku.
5. **Raio das bordas.** Sem `shell.json`, `app.systemRadius` já cai em `Tokens.radius`; só definir um valor padrão no `Tokens` do Kappa.
6. **Empacotamento.** Instalar o novo módulo QML em `/usr/share/kappa-file-manager/qml/Kappa/Ui/...` (já entra no `cp -r qml/.`),
   tirar `ryoku-desktop` de `depends` e deixá-lo em `optdepends` ("tema e raio nativos do Ryoku").
   O launcher (`packaging/kappa-file-manager`) roda `quickshell -p .../shell.qml`, então o diretório do módulo precisa estar
   no caminho de import (basta ficar ao lado do `shell.qml`).
7. **Atualizar documentação.** `AGENTS.md` (item 1 e regras de design) e `README.md` ("Requirements"), que hoje descrevem o Ryoku como base.

## Fontes

O visual depende de fontes que o Ryoku instala: Fraunces (`display`), Space Grotesk (`ui`), SpaceMono ou JetBrainsMono Nerd Font
(`mono`, também usada nos ícones de glifo) e Noto Sans CJK JP (`jp`). Em outro desktop:
- Declarar como `optdepends` (`ttf-space-grotesk`, `ttf-fraunces`, `ttf-jetbrains-mono-nerd`, `noto-fonts-cjk`).
- Ter fallback no `Tokens` (por exemplo `sans-serif` e `monospace`), senão os glifos Nerd Font e o kanji 河 aparecem quebrados.

## Outras dependências que já são neutras

Funcionam em qualquer desktop, só conferir os pacotes:

- `quickshell` (precisa de Wayland; é o runtime do QML). Já roda em KDE Wayland.
- `xdg-utils`, `glib2` (`gio launch` do "Abrir com"), `udisks2` (montar e ejetar).
- Opcionais: `kdeconnect`, `kio-fuse`, `rclone`, `matugen`, `swww` (só para definir wallpaper), um terminal para "Abrir terminal aqui".

## Pontos específicos do Ryoku/Hyprland a revisar

- **Wallpaper:** o botão de definir wallpaper chama `swww img` (`App.qml`). Em KDE/GNOME precisa de outro comando
  (`plasma-apply-wallpaperimage`, `gsettings`) ou esconder o botão quando o `swww` não existe.
- **Portal e ID do app:** `QS_APP_ID=kappa-file-manager` combina com o `.desktop`. Em KDE isso já agrupa a janela corretamente.
- **Gerenciador padrão (`--set-default`):** funciona em qualquer desktop, mas em KDE/GNOME o Dolphin ou o Nautilus costuma
  segurar o nome `org.freedesktop.FileManager1`; o serviço do usuário só vale se eles não estiverem rodando.

## Como testar

1. Container ou VM Arch com KDE Plasma (Wayland), sem nenhum pacote `ryoku-*`.
2. Instalar só `quickshell` e o pacote do Kappa já sem `ryoku-desktop`.
3. Rodar `kappa-file-manager` e conferir: abre, cores e fontes legíveis, raio padrão, idioma pelo `LANG`, tema claro e escuro,
   arrastar e soltar, "Abrir com", barra de uso dos discos, KDE Connect.
4. `qmllint qml/*.qml` e `timeout 2s quickshell -p qml/shell.qml` sem erro de import.

## Esforço estimado

Cerca de meio dia, mais o tempo de testar em um KDE limpo. O risco principal é visual (cores e fontes diferentes sem o Ryoku),
não funcional.
