<p align="center">
  <img src="assets/logo.png" alt="Kappa logo" width="128" height="128">
</p>

<h1 align="center">Kappa File Manager (河)</h1>

A brutalist, high-performance file manager made **for** the **Ryoku OS** ecosystem, with a **Rust** backend and a native **QML / Quickshell** interface.

> Version **1.1.0**. Kappa is an independent community project. It is **not an official Ryoku app** and is not maintained by the Ryoku team.

Inspired by the depth and robustness of **KDE Dolphin**, Kappa takes Dolphin's best ideas (transparent device browsing, KIO-Fuse, KDE Connect integration, XDG places, a clean separation of model and view) and rebuilds them from scratch on a fast **Rust 2024** core, wearing the Ryoku design system.

---

## Screenshots

| | |
| :---: | :---: |
| ![List view](screenshots/01-list.png)<br>**List view** | ![Grid view with multi-selection](screenshots/02-grid-multiselect.png)<br>**Grid view and multi-selection** |
| ![Details panel](screenshots/03-details.png)<br>**Details panel** | ![Grouped by type](screenshots/04-grouped-by-type.png)<br>**Grouped by type** |
| ![Sort menu](screenshots/05-sort-menu.png)<br>**Sort menu** | ![Context menu](screenshots/06-context-menu.png)<br>**Context menu** |
| ![Split view](screenshots/07-split-view.png)<br>**Split view (F3)** | ![Editable path bar](screenshots/13-path-bar.png)<br>**Editable path bar with suggestions** |
| ![Copy in progress](screenshots/11-copy-progress.png)<br>**Copy in progress** | ![Copy finished](screenshots/12-copy-done.png)<br>**Copy finished** |
| ![Delete confirmation](screenshots/08-delete-confirm.png)<br>**Delete confirmation** | ![Appearance](screenshots/09-appearance.png)<br>**Appearance** |
| ![Kappa-only theme](screenshots/10-appearance-fixed.png)<br>**Kappa-only theme (Fidelity scheme)** | ![KDE Connect device](screenshots/14-kde-connect.png)<br>**KDE Connect device** |

---

## Features

- **Pure Rust core:** fast asynchronous scanning, inotify watching without reloading the view, safe trash (FreeDesktop Trash spec) and on-the-fly metadata.
- **Dolphin's spirit, in Rust:** access to remote systems and devices through `kio-fuse` and DBus, so a phone's file system can be browsed like a local folder.
- **Ryoku visual language ("Greek-noir yakuza"):** corner radius taken from the Ryoku configuration, 1px hairlines, soft shadows, a vermillion *Hanko* (*eki-stamp*) seal, a monumental 河 kanji in the background and blueprint registration marks (+).
- **Tabs:** a clean single-window view by default; the tab bar slides in when there is more than one tab (`Ctrl+T`, `Ctrl+W`).
- **Split view (`F3`):** two folders side by side with a draggable divider. Each pane has its own navigation, list or grid view, sorting, grouping and search.
- **Inline search:** live filtering with a 150 ms debounce, category chips with live counts and a scope switch (*This folder* or *Everything*). Patterns: `*.pdf` / `img_?.png` (glob over the whole name) and `re:<regex>` (e.g. `re:^foto_\d+\.(jpg|png)$`), case-insensitive; plain text is a substring match.
- **Multi-selection:** `Ctrl+click` toggles, `Shift+click` and `Shift+arrows` select ranges, `Ctrl+A` selects everything. Copy, cut, paste and delete act on every selected item.
- **Transfers with progress:** copy and move show a progress card with speed and time remaining, can be paused, and can be cancelled with `Esc`, including for multi-gigabyte files.
- **Compress and extract:** the context menu compresses the selection to `.zip` or `.tar.gz` and extracts `.zip`, `.tar`, `.tar.gz` and `.tgz` into a new folder, with the same progress card. Extraction is hardened against zip-slip, hostile links and decompression bombs (see [SECURITY.md](SECURITY.md)).
- **Drag out:** drag a file (or a multi-selection) from Kappa into a terminal, chat or editor to hand over its location. A card with the file name (and a count for several files) follows the pointer, the dragged items fade, and a pill shows how many are in the air.
- **Drop to copy or move:** drop files on a folder, on the background of a pane (handy in split view) or on a sidebar entry and Kappa asks *Copy or move?* (`C`, `M`, `Esc`; `Enter` does nothing). Only drags that started in Kappa are accepted.
- **Open with:** the context menu lists the applications registered for the file type (the system default first) and *Other application...* searches every installed one. Apps are launched with `gio launch`, never through a shell.
- **Disk usage:** local drives in the sidebar show a usage bar with used and total space and the percentage.
- **Default file manager:** `kappa-file-manager --set-default` makes folders and "Show in folder" from other apps open in Kappa (`org.freedesktop.FileManager1`), and `--unset-default` goes back. Kappa also takes a folder, file or `file://` URI as an argument.
- **Safe opening:** opening a script, program or `.desktop` launcher asks for confirmation first, judged by the file content and not only its name.
- **Safe deletion:** `Del` opens a confirmation and moves items to the trash; `Shift+Del` deletes permanently after an explicit confirmation.
- **Usable path bar:** click an empty area or press `Ctrl+L` to type a path, with suggestions, `Tab` completion and a clear message for paths that do not exist. In narrow windows the first levels fold into a `…` menu and the editing field grows over the neighbouring buttons.
- **Android phones over USB (MTP):** a phone or handheld in *File transfer* mode appears in the sidebar and opens as a screen with the device header and one card per storage (used, free, total, shortcuts to Downloads, Camera, Pictures...). Inside it behaves like any folder: list or grid, sorting, search and category chips, multi-selection, open a file (downloaded to a private temporary folder), copy, cut, paste, rename, new folder and permanent delete, with the same progress card. In split view the phone takes the left pane and you can copy or move to the other pane. Built in through `libmtp`; no extra helper to install, and a lost cable is detected and recovered from automatically.
- **Scrollable sidebar:** in short windows the sidebar sections scroll and the footer stays in place.
- **Pinned places:** drag a folder from the file list onto the sidebar to pin it under *Places* with a random kanji as its icon; hover a pin and click `✕` to remove it.
- **Reopens where you left:** Kappa remembers only the last folder (`~/.config/kappa/state.json`) and opens there next time.
- **Sorting and grouping:** sort by name, type, date or size (ascending or descending) and group by type with live section counts.
- **Details panel:** a sliding drawer (`Ctrl+I`) with a large preview, MIME type, location and the dominant colors of an image (click one to copy its hex), a clickable location that copies the path, plus a "set as wallpaper" action.
- **Own appearance:** `Ctrl+,` lets Kappa follow the Ryoku theme or use its own palette (scheme, seed color and light/dark mode) without changing the rest of the desktop.
- **SSH servers (via sshfs):** *Servers* in the sidebar lists the servers you connected to; `+` asks for `user@host[:port]` and an optional password. Your SSH keys, agent, `~/.ssh/config` and `known_hosts` do the work, an unknown host is refused until you trust it with `ssh`, and a password is never saved. Browse it like a folder, copy files both ways (deleting there is always permanent, with a confirmation), `⏏` to unmount. Plain FTP is not supported.
- **Google Drive and OneDrive (via rclone):** remotes you already configured with `rclone config` show up under *Cloud* in the sidebar; click one to mount it, browse it like a folder and copy files up to it (deleting there is always permanent, with a confirmation), `⏏` to unmount. Kappa never touches your rclone credentials.
- **KDE Connect and KIO-Fuse:** live detection of paired devices, browsing of the phone's folders, sending files from the context menu, ping, ring, clipboard sharing and mounting.
- **Ryoku internationalization:** follows the system language from `~/.config/ryoku/shell.json` (English or Portuguese).

---

## Architecture

Kappa has two decoupled layers.

1. **Rust core (`src/`):**
   - [`src/core/entry.rs`](src/core/entry.rs): file model, MIME types and locale-aware date and size formatting.
   - [`src/core/path_resolver.rs`](src/core/path_resolver.rs): path validation (suggestions for existing folders, permission checks, broken symlinks and disconnected disks) and autocomplete.
   - [`src/core/search.rs`](src/core/search.rs): asynchronous search engine with instant cancellation through an `AtomicBool`.
   - [`src/core/places.rs`](src/core/places.rs): default system places, mounted devices and KDE Connect devices.
   - [`src/ops/file_ops.rs`](src/ops/file_ops.rs): open, trash, permanent delete, rename and folder creation.
   - [`src/ops/transfer.rs`](src/ops/transfer.rs): batch copy and move that emits JSON progress events.

2. **Interface (`qml/`, QML / Quickshell):**
   - Consumes the system tokens installed under `/usr/lib/qt6/qml/Ryoku/` (`Tokens.qml`, `I18n.qml`).
   - [`qml/KappaTheme.qml`](qml/KappaTheme.qml) wraps those tokens so Kappa can follow the Ryoku theme or use its own palette.
   - Pixel-art vectors with `QtQuick.Shapes` ([`qml/PixelGlyphs.qml`](qml/PixelGlyphs.qml)), registration-cross grid ([`qml/TechCrosses.qml`](qml/TechCrosses.qml)) and the oriental seal ([`qml/HankoSeal.qml`](qml/HankoSeal.qml)).

The interface talks to the backend through a small command-line interface that prints JSON, read with `Quickshell.Io.Process`.

---

## Getting Started

### Requirements

- **Quickshell** and **Qt 6** on a Wayland desktop (KDE, GNOME, Sway, Hyprland, niri, ...). Ryoku OS is optional: if `ryoku-desktop` is installed Kappa follows its theme, radius and language; otherwise it uses its own palette, the system light/dark setting and `LANG`
- **libmtp** for Android phones in MTP mode
- **Rust and Cargo** (edition 2024) to build from source
- Optional: `kdeconnect` and `kio-fuse` for phone integration, `matugen` for the Kappa-only theme, `swww` for "set as wallpaper", `rclone` for Google Drive / OneDrive, `sshfs` for SSH servers

### Install on Arch Linux (AUR)

```bash
paru -S kappa-file-manager
# or
yay -S kappa-file-manager
```

Or build the package straight from this repository:

```bash
git clone https://github.com/satodu/kappa-file-manager.git
cd kappa-file-manager/packaging/aur
makepkg -si
```

Then start **Kappa** from your launcher, or run `kappa-file-manager`. It also takes a folder, a file or a `file://` URI: `kappa-file-manager ~/Downloads` opens there, and a file is selected in its folder.

### Make Kappa your default file manager

```bash
kappa-file-manager --set-default     # folders open in Kappa; "Show in folder" from other apps too
kappa-file-manager --unset-default   # back to the previous one
```

This only touches your own profile: it sets `inode/directory` with `xdg-mime` (remembering the previous default in `~/.config/kappa/previous-default`) and adds a user D-Bus service for `org.freedesktop.FileManager1` in `~/.local/share/dbus-1/services/`. A file manager that is already running keeps answering until you close it. This covers folders and "Show in folder"; it does not replace the open/save dialogs of other apps.

### Run from source

```bash
git clone https://github.com/satodu/kappa-file-manager.git
cd kappa-file-manager
./run.sh
```

Or build the backend and start Quickshell yourself:

```bash
cargo build
quickshell -p qml/shell.qml
```

The interface finds the backend through `KAPPA_BACKEND` and falls back to `target/debug/` next to the `qml/` folder. For testing, `KAPPA_START=<folder>` sets the starting folder and `KAPPA_VIEW=list|grid` sets the initial view.

### Known limitations

- The KDE Connect device screen shows the live battery (with charging state) and cellular network (type and signal), refreshed every 5 seconds from `kdeconnectd` over D-Bus. KDE Connect exposes no storage size, so that card only tells whether the phone is mounted. Actions such as ping and ring call the real `kdeconnect-cli`.
- Archive support covers extracting `.zip`, `.7z`, `.tar`, `.tar.gz` and `.tgz` (compressing makes `.zip` and `.tar.gz`); password-protected archives and other formats (`.rar`, `.tar.xz`, `.zst`) are not supported yet.
- Android phones (MTP) can be browsed, copied to and from, renamed and deleted from, but not yet dragged onto a pane, opened with "Open with…" or inspected in the details panel; the phone only fills the left pane in split view. Copying between two storages of the same phone goes through the computer. Nintendo Switch has not been tested.
- "Open terminal here" uses `$TERMINAL` or the first terminal it finds (`ghostty`, `kitty`, `alacritty`, `foot`, `konsole`, `xterm`).

---

## Keyboard Shortcuts

| Shortcut | Action |
| :--- | :--- |
| `Ctrl+T` | Open a new tab in the current folder |
| `Ctrl+W` | Close the active tab |
| `Ctrl+F` | Focus the inline search |
| `Ctrl+L` or `Alt+D` | Edit the path |
| `Esc` | Clear search, close menus and dialogs, cancel a transfer |
| `Enter` | Open the selected folder or file with the default application |
| `Ctrl+C` / `Ctrl+X` / `Ctrl+V` | Copy / cut / paste |
| `Ctrl+Shift+C` | Copy the location (full path) of the selection, or of the current folder |
| `Ctrl+A` | Select everything |
| `Del` / `Shift+Del` | Move to trash (with confirmation) / delete permanently |
| `F2` | Rename |
| `F7` or `Ctrl+Shift+N` | New folder (opens ready to rename) |
| `F3` | Split view |
| `Ctrl+I` or `Alt+Enter` | Toggle the details panel |
| `Ctrl+H` | Show or hide hidden files |
| `Ctrl+,` | Open Appearance |

---

## Design System and Customization

- **Dynamic corner radius:** every component follows the radius configured in Ryoku (`~/.config/ryoku/shell.json`, `theme.attributes.sizing.radius_widget`, falling back to `Tokens.radius`).
- **Appearance:** Kappa follows the Ryoku theme by default. In **Fixed in Kappa** mode it generates its own Material palette with `matugen` (scheme, seed color, light or dark) and stores it in `~/.config/kappa/theme.json`.
- **Sorting and grouping:** the **Sort** button opens a menu to sort by **Name**, **Type**, **Date** or **Size**, ascending or descending; column headers are clickable. **Group by type** creates sections (`FOLDERS_`, `IMAGES_`, `DOCUMENTS_`, `AUDIO_`, `VIDEOS_`, `CODE_`, `OTHER_`) with live counts.
- **Context menu:** open, open in a new tab, open a terminal here, cut, copy, paste, send to (KDE Connect devices, USB drives, zip, clipboard), rename, trash and properties, plus a dedicated section for audio tracks that plays them in Ryotunes.

---

## License

Kappa is released under the [BSD Zero Clause License (0BSD)](LICENSE): you may use, copy, modify and distribute it for any purpose, with no attribution required.

---

## Design and Credits

- The original design was created in **FigCraft** and lives in [`design/kappa-file-manager.figcraft`](design/kappa-file-manager.figcraft).
- Kappa follows the visual identity and guidelines of **Ryoku** but is an independent project and is not officially affiliated with it.
