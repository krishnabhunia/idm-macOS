#!/bin/bash
# Create a development-signed copy of the app with its Safari extension.
# This does not install it, replace the input bundle, or enable it in Safari.
set -eu
if [[ $# != 4 || ! "$1" =~ ^[A-Z0-9]{10}$ || "$2" == '-' || ! -d "$3/Contents" || "$4" != *.app || -e "$4" ]]; then
    echo "Usage: $0 TEAM_ID 'Apple Development: Name (ID)' INPUT.app NEW_OUTPUT.app" >&2
    exit 2
fi
team="$1"
identity="$2"
src="$3"
app="$4"
here="$(cd "$(dirname "$0")" && pwd)"
minimum=$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$here/Info.plist")
if [[ $(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$src/Contents/Info.plist") != "$minimum" ]]; then
    echo "Rebuild IDM.app for macOS $minimum before adding the Safari extension." >&2
    exit 1
fi
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
"$here/../build.sh" "$temp/browser"
/usr/bin/ditto "$src" "$app"
ext="$app/Contents/PlugIns/IDMSafari.appex"
mkdir -p "$ext/Contents/MacOS" "$ext/Contents/Resources"
cp "$temp/browser/Safari/"* "$ext/Contents/Resources/"
cp "$here/Info.plist" "$ext/Contents/"
# Keep both targets' versions in sync.
for key in CFBundleVersion CFBundleShortVersionString; do
    value=$(/usr/libexec/PlistBuddy -c "Print :$key" "$app/Contents/Info.plist")
    /usr/libexec/PlistBuddy -c "Set :$key $value" "$ext/Contents/Info.plist"
done
for target in app extension; do
    sandbox=''
    if [[ "$target" == extension ]]; then sandbox='<key>com.apple.security.app-sandbox</key><true/>'; fi
    cat > "$temp/$target.entitlements" <<ENTITLEMENTS
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  $sandbox
  <key>com.apple.security.application-groups</key>
  <array><string>$team.com.krishnabhunia.idm.shared</string></array>
</dict></plist>
ENTITLEMENTS
done
# A standard Safari Web Extension target, built without modifying an Xcode project.
xcrun --sdk macosx swiftc -swift-version 5 -O -parse-as-library -application-extension \
    -target "$(uname -m)-apple-macosx$minimum" -module-name IDMSafari \
    -framework SafariServices -framework Security -Xlinker -e -Xlinker _NSExtensionMain \
    "$here/../Protocol/BrowserProtocol.swift" "$here/Handler.swift" \
    -o "$ext/Contents/MacOS/IDMSafari"
if [[ -n "${IDM_EXTENSION_PROFILE:-}" ]]; then
    cp "$IDM_EXTENSION_PROFILE" "$ext/Contents/embedded.provisionprofile"
fi
if [[ -n "${IDM_APP_PROFILE:-}" ]]; then
    cp "$IDM_APP_PROFILE" "$app/Contents/embedded.provisionprofile"
fi
codesign --force --sign "$identity" --options runtime "$app/Contents/MacOS/IDMBridge"
codesign --force --sign "$identity" --options runtime --entitlements "$temp/extension.entitlements" "$ext"
codesign --force --sign "$identity" --options runtime --entitlements "$temp/app.entitlements" "$app"
codesign --verify --deep --strict "$app"
echo "Created $app. Open it and enable IDM for Safari under Safari → Settings → Extensions."
