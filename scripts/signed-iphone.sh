#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# != 3 || ! $1 =~ ^[A-Z0-9]{10}$ || ! $2 =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ || ! $3 =~ ^[a-z0-9-]+(\.[a-z0-9-]+)+$ ]]; then
    echo 'Usage: signed-iphone.sh TEAM_ID bundle.identifier domain.example' >&2
    exit 2
fi
# Local development profiles must already include app groups, APNs and associated domains.
xcodebuild -project AdastrionCode.xcodeproj -scheme AdastrionCode -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath "$PWD/build/Signed" \
    DEVELOPMENT_TEAM="$1" ADASTRION_APP_BUNDLE="$2" ADASTRION_LINK_HOST="$3" \
    ADASTRION_MAIN_ENTITLEMENTS=Signing/iPhone.entitlements ADASTRION_SHARE_ENTITLEMENTS=Signing/Share.entitlements \
    ADASTRION_APNS_ENVIRONMENT=development 'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) ADASTRION_SIGNED_PUSH' build
app="$PWD/build/Signed/Build/Products/Release-iphoneos/AdastrionCode.app"
codesign --verify --deep --strict "$app"
codesign -d --entitlements :- "$app" | plutil -extract aps-environment raw - | grep -qx development
