#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail
cd "$(dirname "$0")/.."
args=(-project AdastrionCode.xcodeproj -scheme AdastrionCode -derivedDataPath "$PWD/build/DerivedData")
case "$1" in
    iphone)
        device="$(xcrun simctl list devices available -j | python3 -c '
import json, sys
devices = json.load(sys.stdin)["devices"]
for runtime, phones in reversed(sorted(devices.items())):
    if ".iOS-" not in runtime:
        continue
    for phone in phones:
        if phone["name"].startswith("iPhone"):
            print(runtime, phone["name"], file=sys.stderr)
            print(phone["udid"])
            sys.exit(0)
sys.exit("No available iPhone simulator")
')"
        args+=(-destination "platform=iOS Simulator,id=$device")
        ;;
    mac)
        args+=(-destination "platform=macOS,arch=$(uname -m)" CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=-)
        ;;
    *) echo 'Usage: bash scripts/test.sh iphone|mac' >&2; exit 2 ;;
esac
mkdir -p build
result="$PWD/build/$1-$(date +%s).xcresult"
# -quiet hides why a test failed; print the failures from the result bundle.
xcodebuild "${args[@]}" -parallel-testing-enabled NO -resultBundlePath "$result" -quiet test || {
    status=$?
    xcrun xcresulttool get test-results summary --path "$result" | python3 -c '
import json, sys
for failure in json.load(sys.stdin).get("testFailures", []):
    print("FAILED", failure.get("testName"), "-", failure.get("failureText"))
' || true
    exit "$status"
}
