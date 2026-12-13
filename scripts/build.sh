#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail
cd "$(dirname "$0")/.."
project=(-project AdastrionCode.xcodeproj -scheme AdastrionCode -derivedDataPath "$PWD/build/DerivedData")
products="$PWD/build/DerivedData/Build/Products"
mkdir -p build/packages
case "$1" in
    iphone)
        xcodebuild "${project[@]}" -configuration Release -destination 'generic/platform=iOS' \
            CODE_SIGNING_ALLOWED=NO -quiet build
        app="$products/Release-iphoneos/AdastrionCode.app"
        test -x "$app/AdastrionCode"
        test "$(plutil -extract DTPlatformName raw "$app/Info.plist")" = iphoneos
        test "$(plutil -extract CFBundleURLTypes.0.CFBundleURLSchemes.0 raw "$app/Info.plist")" = adastrion-code
        test -n "$(plutil -extract NSCameraUsageDescription raw "$app/Info.plist")"
        stage="$(mktemp -d)"
        trap 'rm -rf "$stage"' EXIT
        mkdir "$stage/Payload"
        ditto "$app" "$stage/Payload/AdastrionCode.app"
        (cd "$stage" && zip -qr AdastrionCode-unsigned.ipa Payload)
        mv "$stage/AdastrionCode-unsigned.ipa" build/packages/
        ;;
    mac)
        xcodebuild "${project[@]}" -configuration Release -destination 'platform=macOS,arch=arm64' \
            CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- ARCHS="arm64 x86_64" -quiet build
        app="$products/Release/AdastrionCode.app"
        test -x "$app/Contents/MacOS/AdastrionCode"
        test "$(plutil -extract CFBundleURLTypes.0.CFBundleURLSchemes.0 raw "$app/Contents/Info.plist")" = adastrion-code
        lipo "$app/Contents/MacOS/AdastrionCode" -verify_arch arm64 x86_64
        codesign --verify --deep --strict "$app"
        codesign -d --entitlements - --xml "$app" > build/entitlements.plist
        # The Mac app hosts Code work (Pi, git and the person's tools in folders they add): it runs outside the App Sandbox.
        if /usr/libexec/PlistBuddy -c "Print :com.apple.security.app-sandbox" build/entitlements.plist 2>/dev/null | grep -qx true; then
            echo 'The Mac app must not be sandboxed.' >&2; exit 1
        fi
        ditto -c -k --keepParent "$app" build/packages/AdastrionCode-mac-universal.zip
        ;;
    *) echo 'Usage: bash scripts/build.sh iphone|mac' >&2; exit 2 ;;
esac
(cd build/packages && shasum -a 256 AdastrionCode-* > SHA256SUMS)
