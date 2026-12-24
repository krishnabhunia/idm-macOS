#!/bin/bash
# Builds "build/Mac Internet Files Download Manager.app".
#
# Needs Xcode 27 and Node.js 20 or later (for the browser extension).
# The app is signed with $SIGN_IDENTITY, else with the identity made by make-signing-identity.sh, else ad hoc.
set -euo pipefail

name="Mac Internet Files Download Manager"
local_identity="$name Local"
macos="$(cd "$(dirname "$0")/.." && pwd)"
extension="$macos/../common/browser-extension/scripts/build.mjs"
app="$macos/build/$name.app"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

command -v node >/dev/null || { echo "Node.js is needed to build the browser extension: https://nodejs.org" >&2; exit 1; }
[ -f "$extension" ] || { echo "The browser extension is missing: $extension" >&2; exit 1; }

cd "$macos"
swift build -c release
products="$(swift build -c release --show-bin-path)"

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources"
cp "$products/MacDownloadManager" "$app/Contents/MacOS/"
cp "$products/NativeMessagingHost" "$app/Contents/Helpers/"

version="$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' Sources/DownloadCore/Model/AppIdentity.swift)"
[ -n "$version" ] || { echo "No version found in AppIdentity.swift" >&2; exit 1; }
cp Resources/Info.plist "$app/Contents/Info.plist"
for key in CFBundleShortVersionString CFBundleVersion; do
  /usr/libexec/PlistBuddy -c "Set :$key $version" "$app/Contents/Info.plist"
done

python3 scripts/make-icon.py "$work/AppIcon.iconset"
iconutil --convert icns --output "$app/Contents/Resources/AppIcon.icns" "$work/AppIcon.iconset"

# The accent colour. Only Xcode has this tool, not the Command Line Tools. Without it the app uses the colour of the Mac.
if xcrun --find actool >/dev/null 2>&1; then
  xcrun actool Resources/Assets.xcassets --compile "$app/Contents/Resources" --platform macosx \
    --minimum-deployment-target 27.0 --accent-color AccentColor \
    --output-partial-info-plist "$work/assets.plist" --output-format human-readable-text >/dev/null
else
  echo "actool not found: the app will use the accent colour of the Mac." >&2
fi

node "$extension" "$app/Contents/Resources/BrowserExtension"

identity="${SIGN_IDENTITY:-}"
if [ -z "$identity" ]; then
  if security find-identity -v -p codesigning | grep -F "\"$local_identity\"" >/dev/null; then identity="$local_identity"; else identity="-"; fi
fi
if [ "$identity" = "-" ]; then
  echo "Signing ad hoc. macOS will ask again for permissions after each build." >&2
  echo "Run scripts/make-signing-identity.sh once to avoid that." >&2
fi
# From the inside out: the signature of the app covers the helper.
bundle_id="$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$app/Contents/Info.plist")"
codesign --force --timestamp=none --sign "$identity" --identifier "$bundle_id.helper" "$app/Contents/Helpers/NativeMessagingHost"
codesign --force --timestamp=none --sign "$identity" "$app"
codesign --verify --strict --deep "$app"

echo "Built $app"
