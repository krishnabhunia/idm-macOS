#!/bin/bash
# Build an unpacked extension for each browser without third-party tooling.
set -eu
cd "$(dirname "$0")"
out=${1:-../.build/Browser}
for name in Chrome Edge Firefox Safari; do
    root="$out/$name"
    mkdir -p "$root"
    background='"service_worker":"background.js"'
    extra=''
    popup=''
    permission=',"downloads"'
    case "$name" in
        Firefox)
            background='"scripts":["background.js"]'
            extra=', "browser_specific_settings":{"gecko":{"id":"idm@krishnabhunia.com","strict_min_version":"115.0"}}'
            ;;
        Safari)
            background='"scripts":["background.js"]'
            permission=',"contextMenus","storage"'
            popup=',"default_popup":"popup.html"'
            extra=', "content_scripts":[{"matches":["https://*/*","http://*/*"],"js":["safari-links.js"],"run_at":"document_start"}]'
            cp Extension/safari-links.js Extension/popup.* "$root/"
            ;;
    esac
    cat > "$root/manifest.json" <<MANIFEST
{
  "manifest_version": 3,
  "name": "IDM for macOS",
  "version": "1.0.0",
  "description": "Ask before downloading with IDM. Click the extension to find direct media links on the current page.",
  "permissions": ["nativeMessaging","activeTab","scripting"$permission],
  "background": {$background},
  "action": {"default_title":"Media found in IDM"$popup}$extra
}
MANIFEST
    cat Extension/background.js > "$root/background.js"
    echo "attachIDM(globalThis.browser || globalThis.chrome, '$name')" >> "$root/background.js"
done
echo "Built browser extensions in $(cd "$out" && pwd)"
