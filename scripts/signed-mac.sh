#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Local distribution build. Upload to Apple's notary service only on an explicit --notarize run.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# != 5 || $1 != --notarize || $2 != "Developer ID Application: "* || ! $3 =~ ^https://[a-zA-Z0-9.-]+/[-a-zA-Z0-9._/]+/appcast.xml$ || ! $4 =~ ^[A-Za-z0-9+/]{43}=$ || -z $5 ]]; then
    echo 'Usage: signed-mac.sh --notarize "Developer ID Application: …" https://host/releases/appcast.xml PUBLIC_ED_KEY NOTARY_KEYCHAIN_PROFILE' >&2
    exit 2
fi
identity=$2
feed=$3
public=$4
profile=$5
command -v generate_appcast >/dev/null || { echo 'Add the matching Sparkle bin folder to PATH.' >&2; exit 1; }
bash scripts/build.sh mac
out="$PWD/build/distribution"
mkdir -p "$out"
stage=$(mktemp -d "$PWD/build/mac-release.XXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/AdastrionCode.app"
ditto build/DerivedData/Build/Products/Release/AdastrionCode.app "$app"
info="$app/Contents/Info.plist"
version=$(plutil -extract CFBundleShortVersionString raw "$info")
build=$(plutil -extract CFBundleVersion raw "$info")
plutil -insert SUFeedURL -string "$feed" "$info"
plutil -insert SUPublicEDKey -string "$public" "$info"
plutil -insert SUEnableAutomaticChecks -bool YES "$info"
plutil -insert SUAutomaticallyUpdate -bool NO "$info"
fw="$app/Contents/Frameworks/Sparkle.framework"
test -d "$fw"
sign() { codesign --force --options runtime --timestamp --sign "$identity" "$1"; }
for item in "$fw"/Versions/Current/XPCServices/*.xpc "$fw"/Versions/Current/Autoupdate "$fw"/Versions/Current/Updater.app; do
    if [[ -e "$item" ]]; then sign "$item"; fi
done
sign "$fw"
sign "$app"
codesign --verify --deep --strict "$app"
ditto -c -k --keepParent "$app" "$stage/notary.zip"
xcrun notarytool submit "$stage/notary.zip" --keychain-profile "$profile" --wait
xcrun stapler staple "$app"
xcrun stapler validate "$app"
spctl --assess --type execute "$app"
archive="AdastrionCode-$version-$build.zip"
ditto -c -k --keepParent "$app" "$out/$archive"
generate_appcast --download-url-prefix "${feed%appcast.xml}" "$out"
test -s "$out/appcast.xml"
(cd "$out" && shasum -a 256 "$archive" > "$archive.sha256")
