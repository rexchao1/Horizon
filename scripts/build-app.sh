#!/bin/bash
# Builds build/Horizon.app. Changes nothing outside this folder.
# Signing keeps macOS from asking for Screen Recording again after every build. The first Apple
# Development identity is used; set SIGN_IDENTITY to choose another, or "-" for none.
set -euo pipefail
cd "$(dirname "$0")/.."
[ -d /Applications/Xcode.app ] && export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

swift build -c release --product Horizon
swift build -c release --product horizon-guardian
swift build -c release --product horizon-probe
bin="$(swift build -c release --show-bin-path)"
app=build/Horizon.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/Horizon" "$bin/horizon-guardian" "$bin/horizon-probe" "$app/Contents/MacOS/"
cp Resources/Info.plist "$app/Contents/"
cp LICENSE "$app/Contents/Resources/"
cp -R ThirdParty "$app/Contents/Resources/ThirdParty"
if [ ! -f build/AppIcon.icns ]; then
    swift scripts/make-icon.swift build/AppIcon.iconset
    iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
fi
cp build/AppIcon.icns "$app/Contents/Resources/"

identity="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')}"
identity="${identity:--}"
for tool in horizon-guardian horizon-probe; do codesign --force --options runtime --sign "$identity" "$app/Contents/MacOS/$tool"; done
codesign --force --options runtime --entitlements Resources/Horizon.entitlements --sign "$identity" "$app"
codesign --verify --strict "$app"
echo "Built $app"
