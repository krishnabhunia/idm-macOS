#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ $(uname -s) != Darwin ]]; then
    echo 'The native app requires macOS and Xcode. Use swift test to check the portable targets.' >&2
    exit 1
fi
swift build -c release
bin=$(swift build -c release --show-bin-path)
mkdir -p dist
stage=$(mktemp -d "$PWD/.build/packaging.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/IDM.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$stage/AppIcon.iconset"
cp Packaging/Info.plist "$app/Contents/"
cp "$bin/IDMApp" "$bin/IDMBridge" "$app/Contents/MacOS/"
xcrun swift Packaging/Icon.swift "$stage/AppIcon.iconset"
iconutil --convert icns "$stage/AppIcon.iconset" -o "$app/Contents/Resources/AppIcon.icns"
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign - "$app/Contents/MacOS/IDMBridge"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
if [[ -e dist/IDM.app ]]; then
    mv dist/IDM.app "$stage/previous.app"
fi
mv "$app" dist/IDM.app
Browser/build.sh
echo "Built $PWD/dist/IDM.app for $(uname -m)"
