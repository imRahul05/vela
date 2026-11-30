#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${1:-release}"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/Vela.app"

echo "Building Vela ($CONFIG)..."
cd "$ROOT_DIR"
if [ "$CONFIG" = "release" ]; then
  swift build -c release -Xswiftc -Osize -Xlinker -dead_strip
  BIN_DIR="$(swift build -c release -Xswiftc -Osize -Xlinker -dead_strip --show-bin-path)"
else
  swift build -c "$CONFIG"
  BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"
fi
VELA_BIN="$BIN_DIR/Vela"
CLI_BIN="$BIN_DIR/vela-notify"

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$VELA_BIN" "$APP_BUNDLE/Contents/MacOS/Vela"
cp "$CLI_BIN" "$APP_BUNDLE/Contents/MacOS/vela-notify"
if [ "$CONFIG" = "release" ]; then
  strip -x "$APP_BUNDLE/Contents/MacOS/Vela" "$APP_BUNDLE/Contents/MacOS/vela-notify" 2>/dev/null || true
fi
cp "$ROOT_DIR/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
if [ -f "$ROOT_DIR/Resources/AppIcon.icns" ]; then
  cp "$ROOT_DIR/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi
if [ -f "$ROOT_DIR/Resources/VelaIcon.png" ]; then
  cp "$ROOT_DIR/Resources/VelaIcon.png" "$APP_BUNDLE/Contents/Resources/VelaIcon.png"
fi
cp -R "$ROOT_DIR/Resources/hooks" "$APP_BUNDLE/Contents/Resources/hooks"

# Now Playing helper: loaded into Apple's /usr/bin/perl at runtime (MediaRemote only answers Apple platform binaries).
echo "Compiling VelaNowPlaying.dylib..."
clang -dynamiclib -Os -arch arm64 -fobjc-arc -framework Foundation -Wl,-dead_strip \
  "$ROOT_DIR/Helpers/NowPlayingHelper/VelaNowPlaying.m" \
  -o "$APP_BUNDLE/Contents/Resources/VelaNowPlaying.dylib"
strip -x "$APP_BUNDLE/Contents/Resources/VelaNowPlaying.dylib"

chmod +x "$APP_BUNDLE/Contents/MacOS/Vela" "$APP_BUNDLE/Contents/MacOS/vela-notify"

echo "Signing Vela.app (ad-hoc)..."
codesign --force --deep --sign - "$APP_BUNDLE" >/dev/null 2>&1 || true

echo "Built: $APP_BUNDLE"
echo "CLI:   $APP_BUNDLE/Contents/MacOS/vela-notify"
