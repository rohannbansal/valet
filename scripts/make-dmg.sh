#!/bin/bash
# Package Valet.app into a styled, compressed DMG.
# Usage: scripts/make-dmg.sh <path-to-Valet.app> <version> <out-dir>
# Output: <out-dir>/Valet-<version>.dmg and Valet-<version>.dmg.sha256
# Needs Finder automation permission (AppleScript lays out the window).
set -euo pipefail

[ $# -eq 3 ] || { echo "usage: $0 <path-to-Valet.app> <version> <out-dir>" >&2; exit 2; }
APP=$1; VERSION=$2; OUT=$3
HERE=$(cd "$(dirname "$0")" && pwd)
BG_DIR="$HERE/../packaging"
VOL="Valet $VERSION"
DMG="$OUT/Valet-$VERSION.dmg"

[ -d "$APP" ] || { echo "error: no app at $APP" >&2; exit 1; }
[ -f "$BG_DIR/dmg-background.png" ] && [ -f "$BG_DIR/dmg-background@2x.png" ] \
  || { echo "error: background PNGs missing in $BG_DIR" >&2; exit 1; }
[ ! -e "/Volumes/$VOL" ] || { echo "error: /Volumes/$VOL already mounted; eject it first" >&2; exit 1; }

echo "Verifying signature..."
codesign --verify --deep --strict "$APP" || { echo "error: codesign verification failed" >&2; exit 1; }

mkdir -p "$OUT"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/valet-dmg.XXXXXX")
DEV=""
cleanup() {
  if [ -n "$DEV" ]; then hdiutil detach "$DEV" -force >/dev/null 2>&1 || true; fi
  rm -rf "$TMP"
}
trap cleanup EXIT

# Staging folder
STAGE="$TMP/stage"
mkdir -p "$STAGE/.background"
ditto "$APP" "$STAGE/Valet.app"
ln -s /Applications "$STAGE/Applications"
# 1x + 2x in one multi-representation TIFF so Retina windows stay sharp
tiffutil -cathidpicheck "$BG_DIR/dmg-background.png" "$BG_DIR/dmg-background@2x.png" \
  -out "$STAGE/.background/background.tiff" >/dev/null

# Writable image
RW="$TMP/rw.dmg"
SIZE_MB=$(( $(du -sm "$STAGE" | cut -f1) + 20 ))
hdiutil create -quiet -srcfolder "$STAGE" -volname "$VOL" -fs HFS+ -format UDRW -size "${SIZE_MB}m" "$RW"
DEV=$(hdiutil attach -readwrite -noverify -noautoopen "$RW" | awk '/Apple_HFS/ {print $1; exit}')
[ -n "$DEV" ] || { echo "error: attach failed" >&2; exit 1; }
sleep 2

# Window layout: 660x400 content, 128pt icons, hidden toolbar/sidebar.
# Title bar adds ~28pt to the bounds height when the toolbar is hidden.
echo "Laying out Finder window (may prompt for Finder automation permission)..."
osascript <<OSA
tell application "Finder"
  tell disk "$VOL"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {200, 120, 860, 548}
    set opts to the icon view options of container window
    set arrangement of opts to not arranged
    set icon size of opts to 128
    set text size of opts to 13
    set background picture of opts to file ".background:background.tiff"
    set position of item "Valet.app" of container window to {184, 214}
    set position of item "Applications" of container window to {476, 214}
    update without registering applications
    delay 2
    close
  end tell
end tell
OSA

# Make sure .DS_Store hit the disk
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -f "/Volumes/$VOL/.DS_Store" ] && break; sleep 1; done
[ -f "/Volumes/$VOL/.DS_Store" ] || { echo "error: Finder did not write .DS_Store (automation permission denied?)" >&2; exit 1; }
sync
chflags hidden "/Volumes/$VOL/.background" 2>/dev/null || true
hdiutil detach "$DEV" -quiet || { sleep 3; hdiutil detach "$DEV" -force -quiet; }
DEV=""

# Compress to final read-only image (replace our own previous output only)
rm -f "$DMG" "$DMG.sha256"
hdiutil convert "$RW" -quiet -format UDZO -imagekey zlib-level=9 -o "$DMG"
(cd "$OUT" && shasum -a 256 "Valet-$VERSION.dmg" > "Valet-$VERSION.dmg.sha256")
echo "Done: $DMG"
cat "$DMG.sha256"
