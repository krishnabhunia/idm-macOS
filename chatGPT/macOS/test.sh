#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
python3 --version
node --version
swift test
Browser/test.sh
if [[ $(uname -s) == Darwin ]]; then
    ./build.sh
else
    swiftc -frontend -parse -target arm64-apple-macosx13.0 Sources/IDMApp/*.swift
    swiftc -frontend -parse -target arm64-apple-macosx13.0 Packaging/Icon.swift
    echo "Checked portable targets and Swift syntax. Run on macOS to compile the app and Safari handler."
fi
