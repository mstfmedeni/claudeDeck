#!/bin/sh
# Packs build/ClaudeDeck.app into build/ClaudeDeck.dmg (drag-to-Applications layout).
#
#   ./make-dmg.sh              unsigned DMG (fine for testing)
#   ./make-dmg.sh <identity>   DMG signed with that codesign identity (notarize.sh passes its
#                              Developer ID; notarization and stapling happen there)
set -eu
cd "$(dirname "$0")"

APP=build/ClaudeDeck.app
DMG=build/ClaudeDeck.dmg
STAGE=build/dmg-stage

[ -d "$APP" ] || { echo "❌ $APP not found; run ./build.sh first" >&2; exit 1; }

rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/ClaudeDeck.app"
ln -s /Applications "$STAGE/Applications"
if ! hdiutil create -volname ClaudeDeck -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" -quiet; then
  # -srcfolder can fail with "Resource busy" (seen while Time Machine starts a backup): build it
  # by hand instead (blank image, attach, copy, detach, compress).
  echo "hdiutil -srcfolder failed; building the DMG by hand" >&2
  RW=build/ClaudeDeck-rw.dmg
  rm -f "$RW"
  SIZE=$(( $(du -sm "$STAGE" | cut -f1) + 40 ))
  hdiutil create -size "${SIZE}m" -fs HFS+ -volname ClaudeDeck -ov "$RW" -quiet
  MOUNT=$(hdiutil attach "$RW" -nobrowse -noverify -noautoopen | awk -F'\t' '/Apple_HFS/ {print $NF}')
  [ -n "$MOUNT" ] || { echo "❌ couldn't attach $RW" >&2; exit 1; }
  ditto "$STAGE" "$MOUNT"
  hdiutil detach "$MOUNT" -quiet
  hdiutil convert "$RW" -format UDZO -ov -o "$DMG" -quiet
  rm -f "$RW"
fi
rm -rf "$STAGE"

if [ -n "${1:-}" ]; then
  codesign --force --timestamp --sign "$1" "$DMG"
  codesign --verify --verbose=2 "$DMG"
fi
echo "DMG: $DMG"
