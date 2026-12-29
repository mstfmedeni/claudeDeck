#!/bin/sh
# Archives ClaudeDeckRemote (iPhone/iPad) and uploads it to App Store Connect for TestFlight.
#
#   ./ios-release.sh            version from Config/Shared.xcconfig, like the Mac app
#   DRY_RUN=1 ./ios-release.sh  archive and export the IPA, print its path and sha256, upload nothing
#   UPLOAD_IPA=<ipa> ./ios-release.sh   upload that exported (gated) IPA as it is: no rebuild, so
#                               its sha256 still matches the gate file
#
# The upload goes through ReleaseGate (app-factory gated-upload.sh): it refuses unless the gate
# file has an UPLOAD GATE PASS for this exact IPA, and records it in the upload ledger. An upload
# the owner asked for skips the minimum gap: UPLOAD_MIN_GAP_MIN=0 ./ios-release.sh
#
# Signs and uploads with an App Store Connect API key (no Xcode account or keychain login needed):
#   ~/.appstoreconnect/private_keys/AuthKey_<KEY_ID>.p8     the key file (never in the repo)
#   ~/.appstoreconnect/claudedeck.env                       ASC_KEY_ID=…  ASC_ISSUER_ID=…
# (or ASC_KEY_ID / ASC_ISSUER_ID / ASC_KEY_PATH in the environment).
# The build number is the next free one in App Store Connect (asc builds next-build-number), set
# at archive time, so the gate's sha256 is for the IPA that is uploaded.
set -eu
cd "$(dirname "$0")"

fail() { printf '\n❌ %s\n' "$1" >&2; exit 1; }

CONFIG="$HOME/.appstoreconnect/claudedeck.env"
# shellcheck disable=SC1090
[ -f "$CONFIG" ] && . "$CONFIG"
: "${ASC_KEY_ID:?set ASC_KEY_ID in $CONFIG (App Store Connect › Users and Access › Integrations › Keys)}"
: "${ASC_ISSUER_ID:?set ASC_ISSUER_ID in $CONFIG}"
ASC_KEY_PATH="${ASC_KEY_PATH:-$HOME/.appstoreconnect/private_keys/AuthKey_$ASC_KEY_ID.p8}"
[ -f "$ASC_KEY_PATH" ] || fail "API key not found: $ASC_KEY_PATH"

VERSION=$(sed -n 's/^ *MARKETING_VERSION *= *//p' Config/Shared.xcconfig | tail -1)
BUILD=$(sed -n 's/^ *CURRENT_PROJECT_VERSION *= *//p' Config/Shared.xcconfig | tail -1)
TEAM=$(sed -n 's/^ *DEVELOPMENT_TEAM *= *//p' Config/Shared.xcconfig | tail -1)
[ -n "$VERSION" ] && [ -n "$BUILD" ] || fail "MARKETING_VERSION / CURRENT_PROJECT_VERSION not found in Config/Shared.xcconfig."
[ -n "$TEAM" ] || TEAM=V6G4B5T63L
ASC_APP_ID=6831753065
ASC_PROFILE=codemagnet
GATED_UPLOAD="$HOME/.claude/skills/app-factory/scripts/gated-upload.sh"
[ -x "$GATED_UPLOAD" ] || fail "gated-upload.sh not found: $GATED_UPLOAD"

[ -z "$(git status --porcelain)" ] || fail "Working tree is not clean; commit first."

if [ -n "${UPLOAD_IPA:-}" ]; then
  [ -f "$UPLOAD_IPA" ] || fail "IPA not found: $UPLOAD_IPA"
  echo "▸ Uploading $UPLOAD_IPA through ReleaseGate (gated-upload.sh), no rebuild…"
  PATH=/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin "$GATED_UPLOAD" ClaudeDeckRemote "$VERSION" "$UPLOAD_IPA" \
    --profile "$ASC_PROFILE" --app "$ASC_APP_ID" || fail "Gated upload refused or failed (see above)."
  echo "✅ ClaudeDeckRemote $VERSION uploaded from $UPLOAD_IPA."
  exit 0
fi

NEXT=$(asc builds next-build-number --app "$ASC_APP_ID" --platform IOS --profile "$ASC_PROFILE" --output json 2>/dev/null \
  | sed -n 's/.*"nextBuildNumber": *"\{0,1\}\([0-9][0-9]*\).*/\1/p' | head -1)
[ -n "$NEXT" ] || fail "Could not read the next build number from App Store Connect (asc builds next-build-number)."
[ "$NEXT" -gt "$BUILD" ] 2>/dev/null && BUILD=$NEXT

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
AUTH="-allowProvisioningUpdates -authenticationKeyPath $ASC_KEY_PATH -authenticationKeyID $ASC_KEY_ID -authenticationKeyIssuerID $ASC_ISSUER_ID"
OUT=build/ios-release
ARCHIVE="$OUT/ClaudeDeckRemote-$VERSION-$BUILD.xcarchive"
rm -rf "$OUT"
mkdir -p "$OUT"

# The screen-sharing library (Go, in the open-screen-sharing submodule): rebuilt every time, it's quick.
echo "▸ Building Libsharing (open-screen-sharing)…"
git submodule update --init --quiet Vendor/open-screen-sharing
PATH="/usr/local/go/bin:$PATH" make -C Vendor/open-screen-sharing lib > "$OUT/libsharing.log" 2>&1 \
  || { tail -20 "$OUT/libsharing.log" >&2; fail "Libsharing build failed (log: $OUT/libsharing.log)."; }

# In-app Tailscale's TailscaleKit (Go, the libtailscale submodule): built when missing or out of date.
echo "▸ Building TailscaleKit (libtailscale)…"
Vendor/TailscaleKit/build.sh > "$OUT/tailscalekit.log" 2>&1 \
  || { tail -20 "$OUT/tailscalekit.log" >&2; fail "TailscaleKit build failed (log: $OUT/tailscalekit.log)."; }

# The project is generated: new source files (here or in the submodule) only build once it's regenerated.
if command -v xcodegen >/dev/null 2>&1; then xcodegen generate --quiet; fi

echo "▸ Archiving ClaudeDeckRemote $VERSION ($BUILD)…"
# shellcheck disable=SC2086
xcodebuild archive -scheme ClaudeDeckRemote -configuration Release -destination 'generic/platform=iOS' \
  -archivePath "$ARCHIVE" -derivedDataPath build/xcode-ios-archive \
  -skipPackagePluginValidation -skipMacroValidation CURRENT_PROJECT_VERSION="$BUILD" $AUTH > "$OUT/archive.log" 2>&1 \
  || { grep -E "error:" "$OUT/archive.log" | head -20 >&2; fail "Archive failed (log: $OUT/archive.log)."; }

cat > "$OUT/ExportOptions.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>export</string>
  <key>teamID</key><string>$TEAM</string>
  <key>signingStyle</key><string>automatic</string>
  <key>uploadSymbols</key><true/>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict></plist>
EOF

echo "▸ Exporting the IPA…"
# System tools only: a Homebrew rsync earlier in PATH breaks Xcode's IPA packaging ("Copy failed").
# shellcheck disable=SC2086
PATH=/usr/bin:/bin:/usr/sbin:/sbin xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist "$OUT/ExportOptions.plist" \
  -exportPath "$OUT/export" $AUTH > "$OUT/export.log" 2>&1 \
  || { grep -iE "error" "$OUT/export.log" | grep -v DVTDeveloperAccountManager | head -20 >&2; fail "Export failed (log: $OUT/export.log)."; }
IPA=$(ls "$OUT"/export/*.ipa 2>/dev/null | head -1)
[ -n "$IPA" ] || fail "No IPA in $OUT/export."
IPA="$(cd "$(dirname "$IPA")" && pwd)/$(basename "$IPA")"
SHA=$(shasum -a 256 "$IPA" | awk '{print $1}')
echo "▸ IPA: $IPA"
echo "  sha256 $SHA  (version $VERSION, build $BUILD, commit $(git rev-parse --short HEAD))"

if [ "${DRY_RUN:-0}" = 1 ]; then
  echo "✅ Dry run: nothing uploaded."
  exit 0
fi

echo "▸ Uploading through ReleaseGate (gated-upload.sh)…"
PATH=/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin "$GATED_UPLOAD" ClaudeDeckRemote "$VERSION" "$IPA" \
  --profile "$ASC_PROFILE" --app "$ASC_APP_ID" || fail "Gated upload refused or failed (see above)."

echo "✅ ClaudeDeckRemote $VERSION ($BUILD) uploaded. App Store Connect processes it for a few minutes, then it shows in TestFlight."
