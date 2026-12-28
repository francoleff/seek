# Search → Seek parity

Seek is a Blood port of Search Browser. Pages still render in macOS WebKit. This checklist maps Search features and modules to the Blood implementation and notes what still needs a Mac to verify, or is not ported.

Legend: **ported** = Blood logic + UI path exists; **logic** = Blood model/tests exist, UI is thinner than Search; **macOS** = needs a live Mac/WebKit check; **gap** = not ported.

## Requested feature set

| Feature | Status | Seek implementation | Notes |
|---|---|---|---|
| Tabs, sidebar and top-bar layouts | ported | `session.toggle_layout`, `app/seek.m` sidebar/top chrome | `⇧⌘S` / View › Toggle Layout |
| Unified address/search bar | ported | `address.resolve`, address field | Hosts navigate; other text searches |
| Pinned tabs | ported | `session.pin_tab` | Shown with a star in the tab list |
| Spaces, colours/gradients, separate data stores | logic | `session.add_space`, `store_id`, `WKWebsiteDataStore` | Store identifier is passed through; verify cookie isolation on device |
| Profiles | logic | `session.add_profile`, profile popup | Personal profile is the default |
| Split View up to 4 panes | ported | `session.split_selected`, pane layout in `seek.m` | `⌥⌘N` |
| Shift-click peek | ported | navigation delegate + `session.open_peek` | Overlay `WKWebView` |
| Tab groups | logic | `session.group_tabs` | Group ids stored; chrome is a flat list |
| Auto-archiving tabs | ported | `session.auto_archive` | Default 12 hours, same idea as Search |
| Per-site rules and custom CSS | ported | `site` package, injected stylesheet | `styles` / hide lists persist in `site.json` |
| Live RSS/Atom folders | logic | `feeds.parse`, `feeds.discover` | Parser + tests; folder chrome is not Arc-complete |
| Bookmarks | ported | `library` + Netscape import/export | `⇧⌘B` |
| History | ported | `library.record_visit` | `⌘Y` opens the latest history hit in this build |
| Downloads | ported | `WKDownloadDelegate` + `library` download rows | Files land in the user Downloads folder |
| Password / keychain | logic | `vault` + `SecItem` in `seek.m` | Save/get helpers exist; autofill UI is not Safari-complete |
| Ad/tracker content blocking | ported | `shield.builtin_json` → `WKContentRuleList` | Same third-party domain idea as Search Shield |
| Arc / Chromium / Firefox importers | logic | `migrate.chromium_bookmarks`, `arc_sidebar`, Firefox row helpers, SQLite reader | Chrome Login Data decryption is not ported |
| Space export | ported | `migrate.export_bundle` / `export_html` | JSON `seek-spaces` and Netscape HTML |
| Developer Mode bar | ported | `site.developer_on`, inspector + reload-from-origin | On by default for localhost |
| Settings | ported | `prefs.Settings` JSON | Appearance, browsing, interface, and privacy controls persist and apply live |
| Keyboard shortcuts | ported | `prefs.default_shortcuts`, menu key equivalents, keyDown | Custom remapping table exists in prefs |

## Search modules

### Browser core and chrome

| Search | Seek | Status |
|---|---|---|
| `App.swift`, `Browser.swift`, `Windows.swift` | `app/main.blood`, `app/seek.m` | ported (single window) |
| `Tab.swift`, `TabBar.swift`, `Side.swift` | `session`, sidebar/top layout | ported |
| `Address.swift`, `Omnibox.swift`, `Engine.swift` | `address` | ported (Search's current field is address-only; Seek also searches, as the original README described) |
| `Pins.swift`, `PinFolders.swift` | `session.pin_tab` | logic |
| `Spaces.swift`, `SpaceGradient.swift` | `session.Space` | logic |
| `Profiles.swift` | `session.Profile` | logic |
| `Split.swift`, `SplitView.swift` | `session.Split` | ported |
| `Peek.swift` | `session.Peek` + shift-click | ported |
| `TabGroup.swift`, `TabGroups.swift` | `session.group_tabs` | logic |
| `Archive.swift`, `Closing.swift` | `session.auto_archive` | ported |
| `Session.swift`, `Store.swift` | `app/persist.blood` | ported |
| `Shortcuts.swift` | `prefs` | ported |
| `Settings.swift`, `Prefs.swift` | `prefs.Settings` | logic |
| `Design.swift` | `app/seek.m` chrome: full-size content, vibrancy, SF Symbols, card stage, space tint | ported (macOS) |

### Library, feeds, site

| Search | Seek | Status |
|---|---|---|
| `Bookmarks.swift`, `BookmarksFile.swift` | `library` | ported |
| `History.swift` | `library` | ported |
| `Loot.swift` (downloads) | download delegate + `library.Download` | ported |
| `LiveFolders.swift` | `feeds` | logic |
| `SiteStyles.swift` | `site.set_css` | ported |
| `Curtain.swift` (hide elements) | `site.hide` | logic (selector list; no click-to-hide picker) |
| `Shield.swift`, `FilterRules.swift` | `shield` | ported (built-in list + EasyList `\|\|domain^` subset) |
| `DevMode.swift` | `site.developer_on` + bar | ported |
| `Find.swift`, `PageFind.swift` | `seek_find` | macOS |
| `Reader.swift` | — | gap |
| `Float.swift`, PiP modules | — | gap |

### Passwords and import

| Search | Seek | Status |
|---|---|---|
| `Vault.swift`, `Passwords.swift` | `vault` + keychain FFI | logic |
| `Passkeys.swift`, `ApplePasswords.swift` | — | gap |
| `Import.swift`, `ImportArc.swift` | `migrate` | logic |
| `ImportZen.swift`, `ImportGeckoTabs.swift` | Firefox bookmark/history row helpers | logic |
| `SpacesExport.swift` | `migrate.export_*` | ported |
| Chromium password decrypt | — | gap (needs CommonCrypto + keychain prompt) |

### Intentionally large Search subsystems not rewritten

These Search trees are tens of thousands of lines and are **gaps** in this port. PARITY lists them so the map is complete.

| Search | Status |
|---|---|
| `Extensions.swift`, `ExtensionShims.swift`, `Crx.swift`, WKWebExtension | gap |
| `DevToolsFull/`, `DevToolsLite/`, `Inspector.swift` | gap (Developer Mode bar only) |
| `ICloudSync.swift`, `Sync.swift`, `Handoff.swift` | gap |
| `Updater.swift` | gap |
| `Bench.swift`, `search-mcp`, `bench-mcp` | gap |
| `Welcome.swift`, `WhatsNew.swift` | gap |
| `AI*.swift` | gap |
| AppleScript `Scripting.swift`, `Search.sdef` | gap |

## Platform verification (macOS only)

These items cannot be proven by `blood test` alone:

- `WKWebView` loads `https` pages with the system WebKit
- `WKContentRuleList` compiles `shield.builtin_json()`
- Per-space `WKWebsiteDataStore` isolation
- Shift-click peek overlay
- Split View pane frames
- Download destination in `~/Downloads`
- Keychain save/get for a Seek-labelled internet password
- SQLite read of a copied Chrome `History` or Firefox `places.sqlite`
- App bundle launch: `open build/Seek.app`

This workspace was built and smoke-launched on Apple Silicon macOS: `blood check`, `blood test`, `blood build app.main`, `SEEK_SMOKE=1`, and a two-second live window.

## Linux

Blood packages compile and test on Linux. The ObjC shim is macOS-only; `app/seek_stub.c` lets the FFI package typecheck. The shipping app is macOS Apple Silicon.
