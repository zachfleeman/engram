#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG="${1:-Debug}"
mkdir -p /tmp/engram-mc
xcodegen generate
xcodebuild -project Engram.xcodeproj \
  -scheme EngramIOS \
  -configuration "$CONFIG" \
  -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO \
  MODULE_CACHE_DIR=/tmp/engram-mc \
  OTHER_SWIFT_FLAGS="-disable-sandbox" \
  build
echo "Built build/Build/Products/${CONFIG}-iphonesimulator/Engram.app"
