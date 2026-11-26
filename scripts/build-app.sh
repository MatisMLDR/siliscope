#!/bin/zsh
# Build Siliscope.app (Release), install it in /Applications and relaunch it.
# Usage: scripts/build-app.sh [Debug|Release]   (INSTALL_DIR=... to install elsewhere)
set -euo pipefail
cd "$(dirname "$0")/.."
# xcode-select may point at the Command Line Tools, which have no xcodebuild.
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
CONFIG="${1:-Release}"
xcodegen generate --quiet
xcodebuild -project Siliscope.xcodeproj -scheme Siliscope -configuration "$CONFIG" \
  -derivedDataPath build -destination 'platform=macOS,arch=arm64' build \
  | grep -E "error:|warning:|BUILD (SUCCEEDED|FAILED)" | grep -v "appintentsmetadataprocessor"
APP="build/Build/Products/$CONFIG/Siliscope.app"
codesign --verify --deep --strict "$APP"
pkill -x Siliscope 2>/dev/null || true
# `open` fails (-600) while the previous instance is still quitting.
for _ in {1..50}; do pgrep -x Siliscope >/dev/null || break; sleep 0.1; done
# Same signature at a stable path: macOS keeps the "Open at Login" registration.
INSTALLED="${INSTALL_DIR:-/Applications}/Siliscope.app"
rm -rf "$INSTALLED"
ditto "$APP" "$INSTALLED"
# ditto keeps the build date: a new one makes Finder drop its cached icon.
touch "$INSTALLED"
codesign --verify --deep --strict "$INSTALLED"
open "$INSTALLED"
echo "→ $INSTALLED"
