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
        test "$(plutil -extract BGTaskSchedulerPermittedIdentifiers.0 raw "$app/Info.plist")" = com.adastrion.code.alerts
        test "$(plutil -extract UIBackgroundModes.0 raw "$app/Info.plist")" = fetch
        test "$(plutil -extract CFBundleDocumentTypes.0.LSItemContentTypes.0 raw "$app/Info.plist")" = public.data
        # iloader signs the extension with the app's own profile and entitlements, rewrites its ID to
        # <app ID>.share and registers group.<app ID>, which both derive at run time. Ship no profile
        # or signature, so that one profile is the only source of entitlements for both bundles.
        share="$app/PlugIns/AdastrionShare.appex"
        id="$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")"
        test -x "$share/AdastrionShare"
        test "$(plutil -extract CFBundleIdentifier raw "$share/Info.plist")" = "$id.share"
        test "$(plutil -extract NSExtension.NSExtensionPointIdentifier raw "$share/Info.plist")" = com.apple.share-services
        test "$(plutil -extract NSExtension.NSExtensionPrincipalClass raw "$share/Info.plist")" = AdastrionShare.ShareViewController
        for key in CFBundleShortVersionString CFBundleVersion; do
            test "$(plutil -extract $key raw "$share/Info.plist")" = "$(plutil -extract $key raw "$app/Info.plist")"
        done
        # One command per assertion: a failed test left of && would not stop set -e.
        for bundle in "$app" "$share"; do
            test ! -e "$bundle/embedded.mobileprovision"
            test ! -e "$bundle/_CodeSignature"
        done
        stage="$(mktemp -d)"
        trap 'rm -rf "$stage"' EXIT
        mkdir "$stage/Payload"
        ditto "$app" "$stage/Payload/AdastrionCode.app"
        (cd "$stage" && zip -qr AdastrionCode-unsigned.ipa Payload)
        mv "$stage/AdastrionCode-unsigned.ipa" build/packages/
        unzip -l build/packages/AdastrionCode-unsigned.ipa Payload/AdastrionCode.app/PlugIns/AdastrionShare.appex/AdastrionShare > /dev/null
        ;;
    mac)
        xcodebuild "${project[@]}" -configuration Release -destination "platform=macOS,arch=$(uname -m)" \
            CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- ARCHS="arm64 x86_64" -quiet build
        app="$products/Release/AdastrionCode.app"
        test -x "$app/Contents/MacOS/AdastrionCode"
        test "$(plutil -extract CFBundleURLTypes.0.CFBundleURLSchemes.0 raw "$app/Contents/Info.plist")" = adastrion-code
        lipo "$app/Contents/MacOS/AdastrionCode" -verify_arch arm64 x86_64
        test ! -e "$app/Contents/PlugIns"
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
