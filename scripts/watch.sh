#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail
cd "$(dirname "$0")/.."
swift test --package-path Watch
xcodebuild -project Watch/AdastrionWatch.xcodeproj -target AdastrionWatch -sdk watchos \
    -configuration Release CODE_SIGNING_ALLOWED=NO SYMROOT="$PWD/build/Watch" -quiet build
app="$PWD/build/Watch/Release-watchos/AdastrionWatch.app"
test -x "$app/AdastrionWatch"
test "$(plutil -extract WKWatchOnly raw "$app/Info.plist")" = true
test "$(plutil -extract DTPlatformName raw "$app/Info.plist")" = watchos
mkdir -p build/packages
ditto -c -k --keepParent "$app" build/packages/AdastrionWatch-unsigned.zip
