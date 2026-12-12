#!/bin/bash
# Builds DiskRescue.app for this Mac.
#
#   scripts/build.sh              build into build/Build/Products/Release
#   scripts/build.sh --install    also copy the app to /Applications
#
# The build is signed ad hoc unless SIGN_IDENTITY names a code signing
# certificate in your keychain. macOS ties Full Disk Access and the other
# privacy permissions to the signature, so with an ad hoc signature they
# have to be granted again after every build; with a certificate (a
# self-signed one is enough) they are kept.
set -euo pipefail
cd "$(dirname "$0")/.."

identity="${SIGN_IDENTITY:--}"
xcodegen generate --quiet
xcodebuild -project DiskRescue.xcodeproj -scheme DiskRescue -configuration Release \
    -derivedDataPath build CODE_SIGN_IDENTITY="$identity" build | grep -E "error|warning: |BUILD" || true

app="build/Build/Products/Release/DiskRescue.app"
[ -d "$app" ] || { echo "Build failed." >&2; exit 1; }
echo "Built $app"

if [ "${1:-}" = "--install" ]; then
    rm -rf /Applications/DiskRescue.app
    ditto "$app" /Applications/DiskRescue.app
    echo "Installed /Applications/DiskRescue.app"
fi
