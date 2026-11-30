#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${1:-release}"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/Vela.app"

echo "Building Vela ($CONFIG)..."
cd "$ROOT_DIR"
if [ "$CONFIG" = "release" ]; then
  swift build -c release -Xswiftc -Osize
  BIN_DIR="$(swift build -c release -Xswiftc -Osize --show-bin-path)"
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
if [ -d "$ROOT_DIR/Resources/Fonts" ]; then
  cp -R "$ROOT_DIR/Resources/Fonts" "$APP_BUNDLE/Contents/Resources/Fonts"
fi

chmod +x "$APP_BUNDLE/Contents/MacOS/Vela" "$APP_BUNDLE/Contents/MacOS/vela-notify"

echo "Signing Vela.app (ad-hoc)..."
codesign --force --deep --sign - "$APP_BUNDLE" >/dev/null 2>&1 || true

echo "Built: $APP_BUNDLE"
echo "CLI:   $APP_BUNDLE/Contents/MacOS/vela-notify"
