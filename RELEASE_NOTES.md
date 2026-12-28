# Seek 1.0.1

Seek 1.0.1 is a Universal open-source release for Apple Silicon and Intel Macs running macOS 15 or later.

## Changes

- Built a Universal macOS binary (`arm64` + `x86_64`) for Apple Silicon and Intel Macs.
- Fixed file downloads for `<a download>` links, `Content-Disposition: attachment`, and non-displayable responses.
- Sanitized download filenames and appended a number when a file with the same name already exists.
- Aligned `LSMinimumSystemVersion` in `Info.plist` to `15.0` to match the compiled binary.
- Updated `build.sh` to produce Universal builds with `lipo`.
- Documented platform support honestly in `README.md`.

## First Launch (Unsigned App)

Seek is an unsigned open-source app. macOS shows a warning the first time you open it.

Bypass the warning in one of two ways:

1. Open **System Settings > Privacy & Security** and click **Open Anyway**.
2. Run this command in Terminal:

```sh
xattr -cr /Applications/Seek.app
```

## Platform Support

- **macOS 15+ (Apple Silicon and Intel):** Supported (Universal binary).
- **Linux:** Not supported yet (no GUI shim yet).
- **Windows:** Not supported yet (no GUI shim yet).
