#!/bin/bash
# Archive Engram for iPhone & iPad (Release) and upload directly to TestFlight / App Store Connect.
#
#   Scripts/release-ios.sh 0.1.0 [build_number]
#
# Needs (once):
#   - App Store Connect app record created for bundle ID `com.zfleeman.engram`
#   - Signed in to Apple Developer team 52D8QSC59S in Xcode (Settings -> Accounts)
# ENGRAM_IOS_EXPORT_ONLY=1 exports an .ipa locally without uploading (for dry-run validation).
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=${1:?usage: Scripts/release-ios.sh <version, e.g. 0.1.0> [build_number]}
[[ $VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "version like 0.1.0 (no v)"; exit 1; }
BUILD_NUMBER=${2:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}

if [ "${ENGRAM_ALLOW_DIRTY:-0}" != 1 ]; then
    [ -z "$(git status --porcelain)" ] || { echo "commit or stash your changes first"; exit 1; }
fi

ARCHIVE="build/EngramIOS-$VERSION-$BUILD_NUMBER.xcarchive"
EXPORT_DIR="build/export-ios-$VERSION-$BUILD_NUMBER"
rm -rf "$ARCHIVE" "$EXPORT_DIR"

./Scripts/generate-project.sh

xcodebuild archive \
    -project Engram.xcodeproj \
    -scheme EngramIOS \
    -configuration Release \
    -destination "generic/platform=iOS" \
    -archivePath "$ARCHIVE" \
    -derivedDataPath build/ios-release-dd \
    -allowProvisioningUpdates \
    MARKETING_VERSION="$VERSION" \
    CURRENT_PROJECT_VERSION="$BUILD_NUMBER"

PLIST="packaging/ios/ExportOptions.plist"
if [ "${ENGRAM_IOS_EXPORT_ONLY:-0}" = 1 ]; then
    PLIST=$(mktemp /tmp/engram-ios-export.XXXXXX.plist)
    trap 'rm -f "$PLIST"' EXIT
    sed 's/<string>upload<\/string>/<string>export<\/string>/' packaging/ios/ExportOptions.plist > "$PLIST"
fi

xcodebuild -exportArchive \
    -archivePath "$ARCHIVE" \
    -exportPath "$EXPORT_DIR" \
    -exportOptionsPlist "$PLIST" \
    -allowProvisioningUpdates

if [ "${ENGRAM_IOS_EXPORT_ONLY:-0}" = 1 ]; then
    echo "exported iOS release to $EXPORT_DIR"
else
    echo "uploaded Engram iOS $VERSION ($BUILD_NUMBER) to TestFlight / App Store Connect"
fi
