#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${1:-release}"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/Vela.app"

echo "Building Vela ($CONFIG)..."
cd "$ROOT_DIR"
if [ "$CONFIG" = "release" ]; then
  swift build -c release -Xswiftc -Osize -Xlinker -dead_strip -Xlinker -no_exported_symbols
  BIN_DIR="$(swift build -c release -Xswiftc -Osize -Xlinker -dead_strip -Xlinker -no_exported_symbols --show-bin-path)"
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

# Signing identity: VELA_SIGN_IDENTITY wins, then a local "Vela Local Signing" certificate
# (scripts/create-local-signing-cert.sh), else ad-hoc. A stable identity keeps the app's code
# requirement identical across builds, so macOS keeps Microphone / System Audio / Calendar grants
# after an update. Ad-hoc signatures change every build and make macOS forget them.
SIGN_IDENTITY="${VELA_SIGN_IDENTITY:-}"
EXPLICIT_IDENTITY=0
if [ -n "$SIGN_IDENTITY" ]; then
  EXPLICIT_IDENTITY=1
elif security find-identity -v -p codesigning 2>/dev/null | grep -q '"Vela Local Signing"'; then
  SIGN_IDENTITY="Vela Local Signing"
fi

if [ -n "$SIGN_IDENTITY" ]; then
  echo "Signing Vela.app with identity: $SIGN_IDENTITY"
  if ! codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_BUNDLE"; then
    if [ "$EXPLICIT_IDENTITY" = "1" ]; then
      echo "error: signing with VELA_SIGN_IDENTITY failed" >&2
      exit 1
    fi
    echo "warning: signing with '$SIGN_IDENTITY' failed; falling back to ad-hoc" >&2
    codesign --force --deep --sign - "$APP_BUNDLE" >/dev/null 2>&1 || true
  fi
else
  echo "Signing Vela.app (ad-hoc)..."
  codesign --force --deep --sign - "$APP_BUNDLE" >/dev/null 2>&1 || true
fi

echo "Built: $APP_BUNDLE"
echo "CLI:   $APP_BUNDLE/Contents/MacOS/vela-notify"
