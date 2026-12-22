#!/bin/zsh
# Builds build/Memory Pressure Dock.app (release, ad-hoc signed).
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
BIN="$(swift build -c release --show-bin-path)/MemoryPressureDock"
APP="build/Memory Pressure Dock.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/Memory Pressure Dock"
# swift build はSDKの版に最低動作環境の版を書くため、ボタンやスイッチが古いmacOSの見た目になる。使ったSDKの版に直す
MIN_OS="$(vtool -show-build "$APP/Contents/MacOS/Memory Pressure Dock" | awk '$1 == "minos" { print $2; exit }')"
vtool -set-build-version macos "$MIN_OS" "$(xcrun --sdk macosx --show-sdk-version)" -replace -output "$APP/Contents/MacOS/Memory Pressure Dock" "$APP/Contents/MacOS/Memory Pressure Dock"
cp Resources/Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
echo "Built: $APP"
