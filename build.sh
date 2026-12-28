#!/bin/sh
# Build a Universal Seek.app (Apple Silicon + Intel) for macOS.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
cd "$ROOT"
export PATH="$HOME/.blood/bin:$PATH"
if ! command -v blood >/dev/null 2>&1; then
    echo "Blood is not on PATH. Install it with:" >&2
    echo "  curl -fsSLO https://github.com/anomalyco/blood/raw/HEAD/tools/install/install.sh && sh install.sh" >&2
    echo "  export PATH=\"\$HOME/.blood/bin:\$PATH\"" >&2
    exit 1
fi
blood pkg lock
blood check
blood test
mkdir -p "$ROOT/build/Seek.app/Contents/MacOS" "$ROOT/build/Seek.app/Contents/Resources"
blood build app.main --target arm64-apple-darwin -o "$ROOT/build/Seek-arm64"
blood build app.main --target x86_64-apple-darwin -o "$ROOT/build/Seek-x86_64"
lipo -create -output "$ROOT/build/Seek.app/Contents/MacOS/Seek" "$ROOT/build/Seek-arm64" "$ROOT/build/Seek-x86_64"
rm -f "$ROOT/build/Seek-arm64" "$ROOT/build/Seek-x86_64"
cp "$ROOT/native/Info.plist" "$ROOT/build/Seek.app/Contents/Info.plist"
if [ ! -f "$ROOT/native/AppIcon.icns" ]; then
    ICONSET="$ROOT/build/AppIcon.iconset"
    rm -rf "$ICONSET"
    swift "$ROOT/native/make_icon.swift" "$ICONSET"
    iconutil -c icns "$ICONSET" -o "$ROOT/native/AppIcon.icns"
fi
cp "$ROOT/native/AppIcon.icns" "$ROOT/build/Seek.app/Contents/Resources/AppIcon.icns"
chmod +x "$ROOT/build/Seek.app/Contents/MacOS/Seek"
lipo -info "$ROOT/build/Seek.app/Contents/MacOS/Seek"
echo "Built $ROOT/build/Seek.app"
echo "Launch with: open \"$ROOT/build/Seek.app\""
