#!/bin/bash
# Build a release of Engram: universal macOS app (arm64 + x86_64), signed with
# Developer ID Application + CloudKit provisioning profile, notarized and stapled,
# zipped cleanly for Homebrew, and Casks/engram.rb written for it.
#
#   Scripts/release.sh 0.1.0
#
# Needs (once):
#   - a "Developer ID Application" certificate in the keychain
#   - notarization credentials stored as a keychain profile named
#     engram-notary (ENGRAM_NOTARY_PROFILE picks another):
#       xcrun notarytool store-credentials engram-notary --apple-id <you> --team-id 52D8QSC59S
#   - ENGRAM_REPO defaults to zachfleeman/engram (for the download URL in the cask)
# ENGRAM_SKIP_NOTARIZE=1 builds, signs, and zips without notarizing (to dry-run the script).
#
# Then: commit Casks/engram.rb, tag v<version>, push, and create the GitHub release with
# dist/Engram-<version>.zip. The repo is its own tap:
#   brew tap zachfleeman/engram https://github.com/zachfleeman/engram
#   brew trust zachfleeman/engram
#   brew install --cask engram
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=${1:?usage: Scripts/release.sh <version, e.g. 0.1.0>}
[[ $VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "version like 0.1.0 (no v)"; exit 1; }
REPO=${ENGRAM_REPO:-zachfleeman/engram}
PROFILE=${ENGRAM_NOTARY_PROFILE:-engram-notary}

if [ "${ENGRAM_ALLOW_DIRTY:-0}" != 1 ]; then
    [ -z "$(git status --porcelain)" ] || { echo "commit or stash your changes first"; exit 1; }
fi
git rev-parse -q --verify "refs/tags/v$VERSION" >/dev/null && { echo "v$VERSION is already tagged"; exit 1; }

identities=$(security find-identity -v -p codesigning)
if [ -z "${ENGRAM_SIGN_IDENTITY:-}" ]; then
    ENGRAM_SIGN_IDENTITY=$(printf '%s\n' "$identities" | sed -n '/Developer ID Application/{s/.*"\(Developer ID Application: [^"]*\)".*/\1/p;q;}')
fi
[ -n "$ENGRAM_SIGN_IDENTITY" ] || { echo "no 'Developer ID Application' certificate in the keychain"; exit 1; }

BUILD_NUMBER=$(git rev-list --count HEAD 2>/dev/null || echo 1)
ARCHIVE="build/Engram-$VERSION.xcarchive"
EXPORT_DIR="build/export-$VERSION"
rm -rf "$ARCHIVE" "$EXPORT_DIR"

./Scripts/generate-project.sh

xcodebuild archive \
    -project Engram.xcodeproj \
    -scheme Engram \
    -configuration Release \
    -destination "generic/platform=macOS" \
    -archivePath "$ARCHIVE" \
    -derivedDataPath build/release-dd \
    -allowProvisioningUpdates \
    ARCHS="arm64 x86_64" \
    ONLY_ACTIVE_ARCH=NO \
    MARKETING_VERSION="$VERSION" \
    CURRENT_PROJECT_VERSION="$BUILD_NUMBER"

xcodebuild -exportArchive \
    -archivePath "$ARCHIVE" \
    -exportPath "$EXPORT_DIR" \
    -exportOptionsPlist packaging/macos/ExportOptions.plist \
    -allowProvisioningUpdates

APP="$EXPORT_DIR/Engram.app"
[ -d "$APP" ] || { echo "error: expected exported app at $APP" >&2; exit 1; }

codesign --verify --strict --deep --verbose=2 "$APP"
lipo -archs "$APP/Contents/MacOS/Engram"
lipo -archs "$APP/Contents/MacOS/engram-cli"
[ -f "$APP/Contents/embedded.provisionprofile" ] || echo "warning: no embedded.provisionprofile found in $APP"

mkdir -p dist
ZIP="dist/Engram-$VERSION.zip"
rm -f "$ZIP"
# Strip xattrs and omit AppleDouble (`._*`) resource forks: Homebrew extracts `.zip` casks with
# `unzip`, which writes `._*` files into the app bundle and breaks sealed-resource code signatures.
xattr -cr "$APP"
ditto -c -k --norsrc --noextattr --keepParent "$APP" "$ZIP"

if [ "${ENGRAM_SKIP_NOTARIZE:-0}" != 1 ]; then
    for attempt in 1 2 3; do
        xcrun notarytool submit "$ZIP" --keychain-profile "$PROFILE" --wait && break
        [ "$attempt" = 3 ] && { echo "notarization upload failed 3 times"; exit 1; }
        echo "upload failed; retrying ($attempt/3)"; sleep 20
    done
    xcrun stapler staple "$APP"
    spctl --assess --type execute --verbose=2 "$APP"
    xattr -cr "$APP"
    rm -f "$ZIP"
    ditto -c -k --norsrc --noextattr --keepParent "$APP" "$ZIP"   # again, with the stapled ticket
fi

# Verify the exact archive Homebrew extracts (`unzip`, not `ditto`) passes codesign + Gatekeeper.
VERIFY_DIR=$(mktemp -d)
trap 'rm -rf "$VERIFY_DIR"' EXIT
unzip -q "$ZIP" -d "$VERIFY_DIR"
if unzip -Z1 "$ZIP" | grep -q '/\._'; then
    echo "error: release zip contains AppleDouble ._* entries" >&2
    exit 1
fi
codesign --verify --strict --deep --verbose=2 "$VERIFY_DIR/Engram.app"
if [ "${ENGRAM_SKIP_NOTARIZE:-0}" != 1 ]; then
    xcrun stapler validate "$VERIFY_DIR/Engram.app"
    spctl --assess --type execute --verbose=2 "$VERIFY_DIR/Engram.app"
fi

SHA=$(shasum -a 256 "$ZIP" | cut -d' ' -f1)
mkdir -p Casks
sed -e "s/@VERSION@/$VERSION/" -e "s/@SHA256@/$SHA/" -e "s#@REPO@#$REPO#g" packaging/homebrew/engram.rb > Casks/engram.rb
echo
echo "built $ZIP ($SHA)"
echo "next: git add Casks/engram.rb && git commit -m \"Release v$VERSION\""
echo "      git tag v$VERSION && git push && git push --tags"
echo "      gh release create v$VERSION $ZIP --title \"Engram $VERSION\" --generate-notes"
