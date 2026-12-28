# Seek 1.0.0

Seek 1.0.0 is the first open-source release of Seek, a native macOS browser written in Blood with a `WKWebView` AppKit shim.

## Changes

- Set app version to `1.0.0` (build `2`).
- Capped the shared URL cache to 4 MB in memory and 32 MB on disk.
- Deferred window backing store allocation until draw time.
- Disabled Web Inspector attachment unless `SEEK_DEBUG` is set.
- Tightened App Transport Security to `NSAllowsArbitraryLoadsInWebContent`.

## First Launch (Unsigned App)

Seek is an unsigned open-source app. macOS shows a warning the first time you open it.

Bypass the warning in one of two ways:

1. Open **System Settings > Privacy & Security** and click **Open Anyway**.
2. Run this command in Terminal:

```sh
xattr -cr /Applications/Seek.app
```

## Requirements

- Apple Silicon Mac (`arm64`)
- macOS 14.0 or later
