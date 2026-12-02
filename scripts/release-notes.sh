#!/usr/bin/env bash
# Build build/release-notes.md for a release.
#   release-notes.sh <tag> [meta.json]
# Order: CHANGELOG section -> notes generated from merged PRs -> nothing (exit 1, caller
# falls back to `gh release create --generate-notes`).
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:?usage: release-notes.sh <tag> [meta.json]}"
META="${2:-build/vela-meta.json}"
VERSION="${TAG#v}"
OUT="build/release-notes.md"
REPO="${GITHUB_REPOSITORY:-imRahul05/vela}"
mkdir -p build

# Latest v* tag strictly before $TAG (the new tag may not exist yet).
PREV="$(printf '%s\n%s\n' "$(git tag --list 'v*')" "$TAG" | sort -uV | grep -x -B1 -- "$TAG" | head -n 1)"
[ "$PREV" = "$TAG" ] && PREV=""

BODY="$(python3 -I scripts/changelog.py extract "$VERSION" 2>/dev/null)"
if [ -z "$BODY" ] && [ -n "$PREV" ]; then
  echo "No CHANGELOG section for $VERSION; generating from merged PRs since $PREV"
  BODY="$(python3 -I scripts/changelog.py generate "$VERSION" --since "$PREV" 2>/dev/null)"
fi
if [ -z "$BODY" ]; then
  echo "Could not build release notes; caller should use --generate-notes"
  rm -f "$OUT"
  exit 1
fi

SIZES=""
if [ -f "$META" ]; then
  SIZES="$(python3 -I - "$META" <<'PY'
import json, sys
m = json.load(open(sys.argv[1]))
print(f"Download {m['dmgBytes'] / 1e6:.1f} MB · Installed {m['installedBytes'] / 1e6:.1f} MB")
PY
)" || SIZES=""
fi

{
  echo "_Released $(date -u +%Y-%m-%d)_"
  echo
  echo "$BODY"
  echo
  [ -n "$SIZES" ] && { echo "$SIZES"; echo; }
  cat <<'FIRST'
### First launch (one-time)
Vela is open source and ad-hoc signed, not notarized yet, so macOS shows "Vela.app Not Opened" the first time:
1. Click **Done** (not Move to Bin).
2. Open **System Settings > Privacy & Security**.
3. Scroll to **"Vela" was blocked** and click **Open Anyway**, then confirm.

Or in Terminal: `xattr -dr com.apple.quarantine /Applications/Vela.app && open /Applications/Vela.app`

FIRST
  if [ -n "$PREV" ]; then
    echo "**Full Changelog**: https://github.com/$REPO/compare/$PREV...$TAG"
  fi
} > "$OUT"
echo "Wrote $OUT (previous tag: ${PREV:-none})"
