#!/bin/bash
# Register a native host for one user and one explicit extension only.
set -eu
umask 077
usage() {
    echo "Usage: $0 Chrome|Edge EXTENSION_ID [PATH_TO_IDM_APP]" >&2
    echo "       $0 Firefox [PATH_TO_IDM_APP]" >&2
    echo "       $0 --remove Chrome|Edge|Firefox" >&2
    exit 2
}
remove=0
if [[ "${1:-}" == "--remove" ]]; then remove=1; shift; fi
case "${1:-}" in
    Chrome) dir='Google/Chrome/NativeMessagingHosts' ;;
    Edge) dir='Microsoft Edge/NativeMessagingHosts' ;;
    Firefox) dir='Mozilla/NativeMessagingHosts' ;;
    *) usage ;;
esac
browser=$1
shift
dir="$HOME/Library/Application Support/$dir"
host='com.krishnabhunia.idm'
manifest="$dir/$host.json"
if ((remove)); then
    [[ $# == 0 ]] || usage
    if [[ -f "$manifest" ]]; then
        /usr/bin/unlink "$manifest"
    fi
    exit 0
fi
if [[ "$browser" == Firefox ]]; then
    allowed='"allowed_extensions": ["idm@krishnabhunia.com"]'
else
    [[ "${1:-}" =~ ^[a-p]{32}$ ]] || usage
    allowed="\"allowed_origins\": [\"chrome-extension://$1/\"]"
    shift
fi
[[ $# -le 1 ]] || usage
app=${1:-/Applications/IDM.app}
helper="$app/Contents/MacOS/IDMBridge"
if [[ "$app" != /* || "$helper" =~ [[:cntrl:]] || "$helper" == *\"* || "$helper" == *\\* || ! -x "$helper" ]]; then
    echo 'Provide an absolute application path with a built IDMBridge executable.' >&2
    exit 1
fi
mkdir -p "$dir"
tmp=$(mktemp "$dir/.idm.XXXXXXXX")
trap 'if [[ -f "$tmp" ]]; then /usr/bin/unlink "$tmp"; fi' EXIT
cat > "$tmp" <<MANIFEST
{
  "name": "$host",
  "description": "IDM for macOS browser bridge",
  "path": "$helper",
  "type": "stdio",
  $allowed
}
MANIFEST
mv -f "$tmp" "$manifest"
echo "Registered IDM for $browser at $manifest"
