<div align="center">

# Seek

**A fast, native browser written in [Blood](https://github.com/anomalyco/blood).** macOS uses a `WKWebView` AppKit shim. Windows uses Win32 and the system WebView2 runtime.

No bundled Chromium. Small footprint. Native chrome on each platform.

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Platform: macOS 15+](https://img.shields.io/badge/macOS-15%2B%20(Universal)-black?logo=apple)](https://github.com/francoleff/seek)
[![Platform: Windows](https://img.shields.io/badge/Windows-x64%20WebView2-0078D6?logo=windows)](https://github.com/francoleff/seek)
[![Language: Blood](https://img.shields.io/badge/Built%20with-Blood%200.0.25-crimson)](https://github.com/anomalyco/blood)
[![CI](https://github.com/francoleff/seek/actions/workflows/ci.yml/badge.svg)](https://github.com/francoleff/seek/actions/workflows/ci.yml)

[Features](#features) • [Quick Start](#quick-start) • [Keyboard Shortcuts](#keyboard-shortcuts) • [Architecture](#architecture) • [Contributing](#contributing) • [Security](SECURITY.md)

</div>

---

## Overview

Seek is a Blood rewrite of [Search Browser](https://github.com/driceroland/Search) (MIT). **Blood** owns the browser state, persistence, importers, content-blocking rules, and settings. Pages render in the system web view: `WKWebView` through `app/seek.m` on macOS, and WebView2 through `app/win/` on Windows.

> **Note:** The product name **Search** and its icon belong to Office Commun. This port is named **Seek**.

## Features

- **Native macOS Chrome** — Full-size content view with vibrancy, SF Symbols, rounded card stage, adaptive light/dark/system appearance, and subtle space-tinted gradients.
- **Sidebar & Top-Bar Layouts** — Switch instantly between vertical sidebar tabs and a horizontal top-bar tab strip (`⇧⌘S`), or collapse the sidebar (`⌘S`).
- **Unified Address & Search Bar** — Leading security/search indicator, live loading progress bar, accent focus ring, and a one-click bookmark star toggle.
- **Spaces & Profiles** — Organize tabs into color-tinted spaces (`+` to create new spaces) with isolated `WKWebsiteDataStore` identifiers and profile support.
- **Split View (up to 4 panes)** — Tile tabs side-by-side or in a grid with crisp hairline dividers (`⌥⌘N`) and easy unsplit (`View › Unsplit`).
- **Shift-Click Peek Overlay** — Preview links in a floating overlay with **Open in Tab** and **Close** controls (`Esc`).
- **Pinned Tabs & Context Menus** — Pin frequently used sites as compact tiles; right-click any tab or pin to pin/unpin, duplicate, copy address, or close.
- **Unified Frosted Popovers** — Scrollable popovers for **Downloads** (click to reveal in Finder), **Bookmarks** (open or delete), **History**, and **Settings**.
- **Customization** — Theme, accent, density, translucency, page zoom, new-tab type, homepage, search engine (including a custom URL template), session restore, tab open position, sidebar side, bookmarks bar, status bar, and shield strictness. Preferences persist in `prefs.json` and apply live.
- **Ad & Tracker Shield** — Built-in `WKContentRuleList` content blocking, toggleable live from Settings.
- **Find in Page & Developer Mode** — Floating find bar (`⌘F`) plus a toggleable Developer Mode bar with inspector access and reload-from-origin (`⇧⌘R`).
- **Per-Site CSS & Auto-Archive** — Inject custom stylesheets or hide rules per site (`site.json`), and automatically archive inactive tabs after 12 hours.
- **Redesigned New Tab Page** — Space-tinted radial glow, clickable recent bookmark tiles, and quick keyboard shortcut hints.

## Quick Start

### Requirements

- Mac (Apple Silicon or Intel)
- macOS 15 or later
- Xcode Command Line Tools / Xcode with the macOS SDK
- [Blood](https://github.com/anomalyco/blood) `0.0.25`

### Platform Support

- **macOS 15+ (Apple Silicon and Intel):** Full native Universal app (`./build.sh`).
- **Windows 10/11 x64:** Native Win32 app using the Evergreen WebView2 runtime (`./build.ps1`). Shortcuts use `Ctrl` in place of `⌘`.
- **Linux:** Not yet supported (only a non-GUI compile stub exists in `app/seek_stub.c`).

### Install Blood

```sh
curl -fsSLO https://github.com/anomalyco/blood/raw/HEAD/tools/install/install.sh &&
  sh install.sh
export PATH="$HOME/.blood/bin:$PATH"
blood --version
```

### Build & Run

```sh
git clone https://github.com/francoleff/seek.git
cd seek
./build.sh
open build/Seek.app
```

`build.sh` locks packages, runs `blood check` and `blood test`, compiles `build/Seek.app`, and copies the app icon and `Info.plist`.

### Windows

Requirements:

- Windows 10 or 11, 64-bit
- [Blood](https://github.com/anomalyco/blood) `0.0.25` on `PATH`
- The Windows SDK (the same one Visual Studio or the Build Tools install)
- The [WebView2 Evergreen Runtime](https://developer.microsoft.com/microsoft-edge/webview2/). `build.ps1` installs it when it is missing.
- PowerShell 5.1 or later

```powershell
git clone https://github.com/francoleff/seek.git
cd seek
.\build.ps1
.\build\Seek.exe
```

`build.ps1` downloads the SQLite amalgamation and the WebView2 loader into `app/vendor/` (gitignored), runs `blood check` and `blood test`, and builds `build/Seek.exe` for `x86_64-pc-windows-msvc`. Blood embeds `app/seek.ico` and the version resource from `app/package.blood`. `WebView2Loader.dll` is copied next to `Seek.exe`; the browser engine itself stays in the system WebView2 runtime.

User data is stored in `%APPDATA%\Seek`. Chrome and Edge imports read `%LOCALAPPDATA%\Google\Chrome\User Data` and `%LOCALAPPDATA%\Microsoft\Edge\User Data`. Set `SEEK_HOME` to isolate a run.

Smoke launch:

```powershell
$env:SEEK_SMOKE = "1"
.\build\Seek.exe
```

### Opening the Unsigned App

Seek is an unsigned open-source app. macOS shows a warning the first time you open it. Bypass the warning with either option:

1. Open **System Settings > Privacy & Security** and click **Open Anyway**.
2. Run this command in Terminal:

```sh
xattr -cr /Applications/Seek.app
```

### Smoke Launch

Launch the window briefly and exit cleanly:

```sh
SEEK_SMOKE=1 ./build/Seek.app/Contents/MacOS/Seek
```

## Keyboard Shortcuts

On Windows the primary modifier is `Ctrl` and `⌥` is `Alt`. The same bindings are stored either way; only the label changes.

| Action | macOS | Windows |
|---|---|---|
| Focus address / search bar | `⌘L` / `⌘K` | `Ctrl+L` / `Ctrl+K` |
| New tab / Close tab | `⌘T` / `⌘W` | `Ctrl+T` / `Ctrl+W` |
| Reopen closed tab | `⇧⌘T` | `Ctrl+Shift+T` |
| Reload / Reload from origin | `⌘R` / `⇧⌘R` | `Ctrl+R` / `Ctrl+Shift+R` |
| Find in page | `⌘F` | `Ctrl+F` |
| Split View | `⌥⌘N` | `Ctrl+Alt+N` |
| Toggle layout / Toggle sidebar | `⇧⌘S` / `⌘S` | `Ctrl+Shift+S` / `Ctrl+S` |
| Bookmark / unbookmark current page | `⇧⌘B` | `Ctrl+Shift+B` |
| Open History popover | `⌘Y` | `Ctrl+Y` |
| Open Downloads popover | `⇧⌘J` | `Ctrl+Shift+J` |
| Open Settings popover | `⌘,` | `Ctrl+,` |
| Dismiss Peek, Find bar, or active popover | `Esc` | `Esc` |

## Architecture

| Path | Role |
|---|---|
| `app/main.blood` | App loop, event routing, settings, and shortcuts |
| `app/render.blood` | Window state JSON snapshot for the AppKit shim |
| `app/persist.blood` | JSON persistence under Application Support |
| `app/seek.h` / `app/seek.m` | AppKit + WebKit shim (`WKWebView`, `WKContentRuleList`, data stores, downloads, Keychain, SQLite) |
| `app/win/` | Win32 + WebView2 shim (window, profiles, downloads, request blocking, Credential Manager, SQLite) |
| `build.ps1` | Windows build for `x86_64-pc-windows-msvc` |
| `pkg/core` | Hosts, site keys, entity & JSON helpers |
| `pkg/address` | Address vs. search resolution and search engines |
| `pkg/session` | Tabs, pins, groups, spaces, profiles, split view, peek, auto-archive |
| `pkg/library` | Bookmarks, history, downloads, Netscape HTML import/export |
| `pkg/feeds` | RSS/Atom parsing and feed discovery |
| `pkg/shield` | Built-in ad/tracker content-blocking rules |
| `pkg/site` | Per-site CSS, hide rules, developer mode |
| `pkg/migrate` | Arc / Chromium / Firefox importers and space export |
| `pkg/vault` | Password metadata (secrets stored in macOS Keychain or Windows Credential Manager) |
| `pkg/prefs` | Settings, appearance, search engine, keyboard shortcuts |
| `native/` | `Info.plist`, macOS icon generator, Windows icon generator, and `AppIcon.icns` |
| `app/seek.ico` | Icon and version art embedded in `Seek.exe` |

User data is stored in `~/Library/Application Support/Seek/` on macOS and `%APPDATA%\Seek` on Windows. Set `SEEK_HOME` to isolate a run.

## Testing

```sh
blood check
blood test
```

The Blood test suite covers URL/search resolution, tab/space/profile state, snapshots, settings, persistence, importers/exporters, RSS/Atom parsing, content-blocking rules, and per-site CSS/developer flags.

See [PARITY.md](PARITY.md) for the full Search-to-Seek feature map.

## Contributing

Contributions, bug reports, and pull requests are welcome! See [CONTRIBUTING.md](CONTRIBUTING.md) for Blood setup, tests, builds, and pull request guidelines.

1. Fork the repository and create a branch from `main`.
2. Make your changes and add/update tests where appropriate.
3. Run `./build.sh` on macOS, `.\build.ps1` on Windows, or `blood check && blood test` to verify.
4. Open a pull request.

Please follow the [Code of Conduct](CODE_OF_CONDUCT.md). Report security issues privately as described in [SECURITY.md](SECURITY.md).

## License & Attribution

MIT License — see [LICENSE](LICENSE) and [NOTICE](NOTICE).

Search Browser sources used as the behavioral reference are MIT licensed, copyright Office Commun. Built with Anomaly's [Blood](https://github.com/anomalyco/blood) programming language.
