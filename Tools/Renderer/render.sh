#!/bin/zsh
# Renders AppIcon (standard/dark/tinted), the launch mark and a widget gallery, and copies the
# brand assets into App/Assets.xcassets. Usage: ./render.sh [simulator-id] [language]
set -e
cd "$(dirname "$0")"
SIM=${1:-booted}
LANG_ARG=${2:-en}
ROOT=../..
xcodegen generate -q
xcodebuild -project Renderer.xcodeproj -scheme Renderer -destination "platform=iOS Simulator,id=$SIM" \
  -derivedDataPath build -quiet build
xcrun simctl install "$SIM" build/Build/Products/Debug-iphonesimulator/Renderer.app
xcrun simctl terminate "$SIM" dev.venus.renderer 2>/dev/null || true
xcrun simctl launch "$SIM" dev.venus.renderer -AppleLanguages "($LANG_ARG)" >/dev/null
sleep 8
OUT=$(xcrun simctl get_app_container "$SIM" dev.venus.renderer data)/Documents
mkdir -p out
cp "$OUT"/*.png out/
cp out/AppIcon.png out/AppIcon-Dark.png out/AppIcon-Tinted.png "$ROOT/App/Assets.xcassets/AppIcon.appiconset/"
for s in 1 2 3; do cp "out/LaunchMark@${s}x.png" "$ROOT/App/Assets.xcassets/LaunchMark.imageset/"; done
for f in widgets-light widgets-dark; do mv "out/$f.png" "out/$f-$LANG_ARG.png"; done
echo "Rendered into $(pwd)/out and App/Assets.xcassets"
