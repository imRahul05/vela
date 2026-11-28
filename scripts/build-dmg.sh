#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
STAGING_DIR="$BUILD_DIR/dmg-staging"
DMG_PATH="$BUILD_DIR/Vela.dmg"

"$ROOT_DIR/scripts/build-app.sh" release

rm -rf "$STAGING_DIR" "$DMG_PATH"
mkdir -p "$STAGING_DIR"

cp -R "$BUILD_DIR/Vela.app" "$STAGING_DIR/Vela.app"
ln -s /Applications "$STAGING_DIR/Applications"

echo "Creating Vela.dmg..."
hdiutil create \
  -volname "Vela" \
  -srcfolder "$STAGING_DIR" \
  -ov \
  -format UDZO \
  "$DMG_PATH" >/dev/null

rm -rf "$STAGING_DIR"

echo "Ready for GitHub Release:"
echo "  $DMG_PATH"
echo "  Example: gh release create v1.0.0 \"$DMG_PATH\" --title \"Vela v1.0.0\""
