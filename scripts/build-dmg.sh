#!/usr/bin/env bash
# Builds, signs, notarizes, and packages Maya.app into Maya.dmg.
# Requires: Apple Developer ID, create-dmg (brew install create-dmg),
# build/python present (run scripts/build-python-env.sh first).
#
# Env required for signing/notarization:
#   DEVELOPER_ID  e.g. "Developer ID Application: Your Name (TEAMID)"
#   TEAM_ID       your 10-char team id
#   APPLE_ID      your Apple ID email
#   APP_PW        an app-specific password
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$(pwd)"
DERIVED="$ROOT/.build/DerivedData"
APP="$DERIVED/Build/Products/Release/Maya.app"
DMG="$ROOT/Maya.dmg"
ENTITLEMENTS="$ROOT/scripts/maya.entitlements"

if [ ! -d "$ROOT/build/python" ]; then
  echo "ERROR: build/python missing. Run scripts/build-python-env.sh first." >&2
  exit 1
fi

echo "Generating project + building Release ..."
xcodegen generate >/dev/null
xcodebuild -project Maya.xcodeproj -scheme Maya \
  -configuration Release -derivedDataPath "$DERIVED" \
  CODE_SIGNING_ALLOWED=NO build

if [ -n "${DEVELOPER_ID:-}" ]; then
  echo "Signing embedded binaries (inside-out) ..."
  # Sign every Mach-O inside the bundle, then the app last.
  find "$APP/Contents/Resources/python" -type f \( -name "*.dylib" -o -name "*.so" \) -print0 |
    while IFS= read -r -d '' lib; do
      codesign --force --options runtime --timestamp --sign "$DEVELOPER_ID" "$lib"
    done
  codesign --force --options runtime --timestamp --sign "$DEVELOPER_ID" \
    "$APP/Contents/Resources/python/bin/python3"
  codesign --force --options runtime --timestamp \
    --entitlements "$ENTITLEMENTS" --sign "$DEVELOPER_ID" "$APP"
  codesign --verify --deep --strict --verbose=2 "$APP"
else
  echo "No DEVELOPER_ID — applying an ad-hoc signature so the bundle seal is valid."
  # The python tree was copied in after Xcode signed the app, breaking the seal.
  # Re-sign the whole bundle ad-hoc so it is not flagged as "damaged".
  codesign --force --deep --sign - "$APP"
  codesign --verify --deep --strict --verbose=2 "$APP" || true
  echo "NOTE: ad-hoc signed (not notarized). Recipients must strip quarantine:"
  echo "      xattr -dr com.apple.quarantine /Applications/Maya.app"
fi

echo "Creating DMG ..."
rm -f "$DMG"
if command -v create-dmg >/dev/null; then
  create-dmg --volname "Maya" --app-drop-link 450 180 \
    --icon "Maya.app" 150 180 --window-size 600 400 "$DMG" "$APP"
else
  hdiutil create -volname Maya -srcfolder "$APP" -ov -format UDZO "$DMG"
fi

if [ -n "${DEVELOPER_ID:-}" ] && [ -n "${APPLE_ID:-}" ]; then
  echo "Notarizing ..."
  xcrun notarytool submit "$DMG" --apple-id "$APPLE_ID" --team-id "$TEAM_ID" \
    --password "$APP_PW" --wait
  xcrun stapler staple "$DMG"
fi

echo "Done: $DMG"
