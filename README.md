<div align="center">

# Seek

**A fast, native macOS browser written in [Blood](https://github.com/anomalyco/blood) with a `WKWebView` AppKit shim.**

No bundled Chromium. Small footprint. Native macOS chrome.

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Platform: macOS 15+](https://img.shields.io/badge/macOS-15%2B%20(Universal)-black?logo=apple)](https://github.com/francoleff/seek)
[![Language: Blood](https://img.shields.io/badge/Built%20with-Blood%200.0.25-crimson)](https://github.com/anomalyco/blood)
[![CI](https://github.com/francoleff/seek/actions/workflows/ci.yml/badge.svg)](https://github.com/francoleff/seek/actions/workflows/ci.yml)

[Features](#features) • [Quick Start](#quick-start) • [Keyboard Shortcuts](#keyboard-shortcuts) • [Architecture](#architecture) • [Contributing](#contributing) • [Security](SECURITY.md)

</div>

---

## Overview

Seek is a Blood rewrite of [Search Browser](https://github.com/driceroland/Search) (MIT). **Blood** owns the browser state, persistence, importers, content-blocking rules, and settings; pages render in the system `WKWebView` through a lightweight Objective-C AppKit shim (`app/seek.m`).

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

- **macOS 15+ (Apple Silicon and Intel):** Full native Universal app.
- **Linux:** Not yet supported (only a non-GUI compile stub exists in `app/seek_stub.c`).
- **Windows:** Not yet supported (no native WebView2/Win32 shim exists yet).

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

| Shortcut | Action |
|---|---|
| `⌘L` / `⌘K` | Focus address / search bar |
| `⌘T` / `⌘W` | New tab / Close tab |
| `⇧⌘T` | Reopen closed tab |
| `⌘R` / `⇧⌘R` | Reload / Reload from origin |
| `⌘F` | Find in page |
| `⌥⌘N` | Split View |
| `⇧⌘S` / `⌘S` | Toggle layout / Toggle sidebar |
| `⇧⌘B` | Bookmark / unbookmark current page |
| `⌘Y` | Open History popover |
| `⇧⌘J` | Open Downloads popover |
| `⌘,` | Open Settings popover |
| `Esc` | Dismiss Peek, Find bar, or active popover |

## Architecture

| Path | Role |
|---|---|
| `app/main.blood` | App loop, event routing, settings, and shortcuts |
| `app/render.blood` | Window state JSON snapshot for the AppKit shim |
| `app/persist.blood` | JSON persistence under Application Support |
| `app/seek.h` / `app/seek.m` | AppKit + WebKit shim (`WKWebView`, `WKContentRuleList`, data stores, downloads, Keychain, SQLite) |
| `pkg/core` | Hosts, site keys, entity & JSON helpers |
| `pkg/address` | Address vs. search resolution and search engines |
| `pkg/session` | Tabs, pins, groups, spaces, profiles, split view, peek, auto-archive |
| `pkg/library` | Bookmarks, history, downloads, Netscape HTML import/export |
| `pkg/feeds` | RSS/Atom parsing and feed discovery |
| `pkg/shield` | Built-in ad/tracker content-blocking rules |
| `pkg/site` | Per-site CSS, hide rules, developer mode |
| `pkg/migrate` | Arc / Chromium / Firefox importers and space export |
| `pkg/vault` | Password metadata (secrets stored in macOS Keychain) |
| `pkg/prefs` | Settings, appearance, search engine, keyboard shortcuts |
| `native/` | `Info.plist`, icon generator, and `AppIcon.icns` |

User data is stored in `~/Library/Application Support/Seek/`. Set `SEEK_HOME` to isolate a run.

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
3. Run `./build.sh` (or `blood check && blood test`) to verify.
4. Open a pull request.

Please follow the [Code of Conduct](CODE_OF_CONDUCT.md). Report security issues privately as described in [SECURITY.md](SECURITY.md).

## License & Attribution

MIT License — see [LICENSE](LICENSE) and [NOTICE](NOTICE).

Search Browser sources used as the behavioral reference are MIT licensed, copyright Office Commun. Built with Anomaly's [Blood](https://github.com/anomalyco/blood) programming language.
