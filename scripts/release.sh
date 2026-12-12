#!/bin/bash
# Builds a signed and notarized DiskRescue disk image that opens on any Mac
# without a Gatekeeper warning.
#
# Needs an Apple Developer Program membership and, once:
#   - a "Developer ID Application" certificate in the keychain;
#   - notary credentials stored with
#       xcrun notarytool store-credentials <profile> --apple-id <id> --team-id <team>
#
# Usage:
#   DEVELOPER_ID="Developer ID Application: Name (TEAMID)" NOTARY_PROFILE=<profile> scripts/release.sh
#
# The result is dist/DiskRescue-<version>.dmg.
set -euo pipefail
cd "$(dirname "$0")/.."

: "${DEVELOPER_ID:?Set DEVELOPER_ID to the name of your Developer ID Application certificate}"
: "${NOTARY_PROFILE:?Set NOTARY_PROFILE to a profile saved with notarytool store-credentials}"

xcodegen generate --quiet
xcodebuild -project DiskRescue.xcodeproj -scheme DiskRescue -configuration Release \
    -derivedDataPath build \
    CODE_SIGN_IDENTITY="$DEVELOPER_ID" \
    ENABLE_HARDENED_RUNTIME=YES \
    OTHER_CODE_SIGN_FLAGS="--timestamp" \
    CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
    clean build | grep -E "error|BUILD" || true

app="build/Build/Products/Release/DiskRescue.app"
[ -d "$app" ] || { echo "Build failed." >&2; exit 1; }
codesign --verify --deep --strict "$app"

version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$app/Contents/Info.plist")
rm -rf dist
mkdir -p dist/image

# The app is notarized first so the ticket can be stapled to it: it then
# opens without a warning even with no network connection.
ditto -c -k --keepParent "$app" dist/DiskRescue.zip
xcrun notarytool submit dist/DiskRescue.zip --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$app"
rm dist/DiskRescue.zip

ditto "$app" dist/image/DiskRescue.app
ln -s /Applications dist/image/Applications
dmg="dist/DiskRescue-$version.dmg"
hdiutil create -volname DiskRescue -srcfolder dist/image -format UDZO -quiet "$dmg"
rm -rf dist/image
codesign --sign "$DEVELOPER_ID" --timestamp "$dmg"
xcrun notarytool submit "$dmg" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$dmg"
spctl --assess --type open --context context:primary-signature --verbose "$dmg"
echo "Ready: $dmg"
