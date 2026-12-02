#!/usr/bin/env bash
# Builds build/Vela.dmg. The mounted image opens as a designed Finder window (background art with a
# drag arrow and a first-launch guide, fixed size, large icons). If Finder scripting is unavailable
# (headless runner, TCC prompt, timeout) the build falls back to a plain DMG so releases never break.
#   scripts/dmg/background.png + background@2x.png are committed; regenerate with
#   swift scripts/make-dmg-background.swift scripts/dmg
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
STAGING_DIR="$BUILD_DIR/dmg-staging"
RW_DMG="$BUILD_DIR/Vela-rw.dmg"
DMG_PATH="$BUILD_DIR/Vela.dmg"
ART_DIR="$ROOT_DIR/scripts/dmg"
VOLNAME="Vela"
STYLE_TIMEOUT="${DMG_STYLE_TIMEOUT:-60}"

"$ROOT_DIR/scripts/build-app.sh" release

rm -rf "$STAGING_DIR" "$DMG_PATH" "$RW_DMG"
mkdir -p "$STAGING_DIR"
cp -R "$BUILD_DIR/Vela.app" "$STAGING_DIR/Vela.app"
ln -s /Applications "$STAGING_DIR/Applications"

plain_dmg() {
  hdiutil create -volname "$VOLNAME" -srcfolder "$STAGING_DIR" -ov -format ULMO "$DMG_PATH" >/dev/null
}

# Runs "$@" and kills it after $STYLE_TIMEOUT seconds. Returns its status (non-zero on timeout).
with_timeout() {
  "$@" & local pid=$!
  ( sleep "$STYLE_TIMEOUT"; kill "$pid" 2>/dev/null ) & local watchdog=$!
  local rc=0; wait "$pid" 2>/dev/null || rc=$?
  kill "$watchdog" 2>/dev/null || true; wait "$watchdog" 2>/dev/null || true
  return "$rc"
}

MOUNT_DEV=""
MOUNT_POINT=""
cleanup_mount() {
  if [ -n "$MOUNT_DEV" ]; then
    for _ in 1 2 3 4 5; do
      if hdiutil detach "$MOUNT_DEV" -quiet 2>/dev/null; then MOUNT_DEV=""; return 0; fi
      sleep 2
    done
    hdiutil detach "$MOUNT_DEV" -force -quiet 2>/dev/null || true
    MOUNT_DEV=""
  fi
}
trap cleanup_mount EXIT

style_dmg() {
  [ -f "$ART_DIR/background.png" ] && [ -f "$ART_DIR/background@2x.png" ] || { echo "no background art"; return 1; }

  local size_mb
  size_mb=$(( $(du -sm "$STAGING_DIR" | cut -f1) + 20 ))
  hdiutil create -volname "$VOLNAME" -srcfolder "$STAGING_DIR" -ov -format UDRW -size "${size_mb}m" "$RW_DMG" >/dev/null

  local out
  out="$(hdiutil attach "$RW_DMG" -readwrite -noverify -noautoopen)" || return 1
  MOUNT_DEV="$(echo "$out" | awk '/^\/dev\// {print $1; exit}')"
  MOUNT_POINT="$(echo "$out" | grep -o '/Volumes/.*' | head -n 1)"
  [ -n "$MOUNT_DEV" ] && [ -d "$MOUNT_POINT" ] || return 1
  local vol; vol="$(basename "$MOUNT_POINT")"

  # Retina-aware background: one multi-resolution TIFF (1x + 2x).
  mkdir -p "$MOUNT_POINT/.background"
  tiffutil -cathidpicheck "$ART_DIR/background.png" "$ART_DIR/background@2x.png" \
    -out "$MOUNT_POINT/.background/background.tiff" 2>/dev/null || return 1
  chflags hidden "$MOUNT_POINT/.background" 2>/dev/null || true

  # Window content is 660x400; bounds include the ~28pt title bar.
  # Icon centres match the arrow in the artwork: Vela (165,150) -> Applications (495,150).
  # Script goes in a file: a backgrounded job (with_timeout) would not inherit a heredoc on stdin.
  local osa="$BUILD_DIR/dmg-style.applescript"
  cat > "$osa" <<OSA
tell application "Finder"
  tell disk "$vol"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {200, 120, 860, 548}
    set opts to the icon view options of container window
    set arrangement of opts to not arranged
    set icon size of opts to 112
    set text size of opts to 13
    set background picture of opts to file ".background:background.tiff"
    set position of item "Vela.app" of container window to {165, 150}
    set position of item "Applications" of container window to {495, 150}
    update without registering applications
    delay 3
    close
  end tell
end tell
OSA
  with_timeout osascript "$osa" || return 1
  rm -f "$osa"

  sync; sleep 2
  [ -f "$MOUNT_POINT/.DS_Store" ] || { echo ".DS_Store not written"; return 1; }
  chflags hidden "$MOUNT_POINT/.DS_Store" 2>/dev/null || true
  cleanup_mount
  hdiutil convert "$RW_DMG" -format ULMO -ov -o "$DMG_PATH" >/dev/null
}

echo "Creating Vela.dmg..."
if style_dmg; then
  echo "Styled DMG window applied."
else
  echo "warning: could not style the DMG window; building a plain DMG instead." >&2
  cleanup_mount
  rm -f "$DMG_PATH"
  plain_dmg
fi

rm -rf "$STAGING_DIR" "$RW_DMG"

echo "Ready for GitHub Release:"
echo "  $DMG_PATH"
echo "  Example: gh release create v1.0.0 \"$DMG_PATH\" --title \"Vela v1.0.0\""
