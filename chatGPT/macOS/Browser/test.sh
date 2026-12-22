#!/bin/bash
set -eu
cd "$(dirname "$0")"
if [[ $(uname -s) == Darwin ]]; then
    MACOSX_DEPLOYMENT_TARGET=$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' Safari/Info.plist)
    export MACOSX_DEPLOYMENT_TARGET
fi
testdir="$(mktemp -d)"
trap 'rm -rf "$testdir"' EXIT
node --test Tests/*.test.cjs
swiftc -swift-version 5 -parse-as-library Protocol/BrowserProtocol.swift Tests/ProtocolTests.swift -o "$testdir/protocol-tests"
"$testdir/protocol-tests"
swiftc -swift-version 5 -emit-module -module-name IDMBridgeProtocol -emit-module-path "$testdir/IDMBridgeProtocol.swiftmodule" Protocol/BrowserProtocol.swift
swiftc -swift-version 5 -typecheck -I "$testdir" ../Sources/IDMApp/BrowserInbox.swift
swiftc -swift-version 5 -typecheck -I "$testdir" ../Sources/IDMBridge/main.swift
if [[ "$(uname -s)" == Darwin ]]; then
    swiftc -swift-version 5 -application-extension -typecheck Protocol/BrowserProtocol.swift Safari/Handler.swift
fi
