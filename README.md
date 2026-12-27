# Seek

A Blood rewrite of [Search Browser](https://github.com/driceroland/Search) (MIT). Seek is a native macOS browser: Blood owns the state, persistence, importers and rules; pages render in the system `WKWebView` through a small Objective-C shim. There is no bundled Chromium.

The product name **Search** and its icon belong to Office Commun. This port is named Seek.

## Requirements

- Apple Silicon Mac
- macOS 15 or later (Blood 0.0.25)
- Xcode Command Line Tools / Xcode with the macOS SDK
- Blood 0.0.25

## Install Blood

```sh
curl -fsSLO https://github.com/anomalyco/blood/raw/HEAD/tools/install/install.sh &&
  sh install.sh
export PATH="$HOME/.blood/bin:$PATH"
blood --version
```

## Build and run (Apple Silicon)

One command from the repository root:

```sh
./build.sh
```

That checks and tests the Blood workspace, builds `build/Seek.app`, and prints the `open` command. To launch:

```sh
open build/Seek.app
```

A smoke launch that opens the window and quits:

```sh
SEEK_SMOKE=1 ./build/Seek.app/Contents/MacOS/Seek
```

Blood commands on their own:

```sh
blood check
blood test
blood build app.main -o /tmp/seek
```

## What is in the tree

| Path | Role |
|---|---|
| `pkg/core` | Hosts, site keys, entity decoding |
| `pkg/address` | Address vs search resolution, engines |
| `pkg/session` | Tabs, pins, groups, spaces, profiles, split view, peek, archive |
| `pkg/library` | Bookmarks, history, downloads, Netscape HTML |
| `pkg/feeds` | RSS/Atom parse and feed discovery |
| `pkg/shield` | Built-in content-blocking rules |
| `pkg/site` | Per-site CSS, hide rules, developer mode |
| `pkg/migrate` | Arc / Chromium / Firefox import and space export |
| `pkg/vault` | Password metadata (secrets go to the macOS keychain) |
| `pkg/prefs` | Settings and keyboard shortcuts |
| `app/` | App loop, JSON persistence, WebKit FFI |
| `app/seek.m` | AppKit + WebKit shim (`WKWebView`, `WKContentRuleList`, data stores, downloads, keychain, SQLite) and Search-style window chrome |
| `native/AppIcon.icns` | Dock and Applications icon |

User data lives in `~/Library/Application Support/Seek/`. Set `SEEK_HOME` to isolate a run.

## Tests

`blood test` covers URL/search resolution, tab/space/profile state, persistence, importers/exporters, RSS/Atom, content-blocking rules, and per-site CSS/hide/developer flags. AppKit/WebKit behaviour is verified by launching the macOS binary.

See [PARITY.md](PARITY.md) for the Search-to-Seek map.

## License

MIT. Search Browser sources used as the behavioural reference are MIT, copyright Office Commun. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
