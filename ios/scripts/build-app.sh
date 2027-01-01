#!/usr/bin/env bash
# Builds Minus.app for the iOS Simulator from the Swift package, so the
# package stays the source of truth instead of an Xcode project. Requires macOS
# with Xcode (xcrun) and an iOS 17 simulator runtime.
#
# Usage: ./scripts/build-app.sh [debug|release]
set -euo pipefail

CONFIGURATION="${1:-debug}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

SDK="$(xcrun --sdk iphonesimulator --show-sdk-path)"
TOOLCHAIN="$(dirname "$(xcrun --find swift)")"
DESTINATION="$(mktemp -t minus-ios-destination).json"
trap 'rm -f "$DESTINATION"' EXIT

# SwiftPM's destination file is the supported way to cross-compile; passing
# flags by hand leaves clang on the macOS sysroot.
cat >"$DESTINATION" <<JSON
{
  "version": 1,
  "sdk": "$SDK",
  "toolchain-bin-dir": "$TOOLCHAIN",
  "target": "arm64-apple-ios17.0-simulator",
  "extra-cc-flags": ["-isysroot", "$SDK", "-target", "arm64-apple-ios17.0-simulator"],
  "extra-cpp-flags": ["-isysroot", "$SDK"],
  "extra-swiftc-flags": ["-sdk", "$SDK"]
}
JSON

swift build \
  --configuration "$CONFIGURATION" \
  --destination "$DESTINATION" \
  --product MinusEmailIOSApp

BIN="$(swift build \
  --configuration "$CONFIGURATION" \
  --destination "$DESTINATION" \
  --show-bin-path)"

APP="$ROOT/build/Minus.app"
rm -rf "$APP"
mkdir -p "$APP"
cp "$BIN/MinusEmailIOSApp" "$APP/Minus"
cp "$ROOT/Resources/Info.plist" "$APP/Info.plist"
# The Google client is the builder's own, so the repository names none.
if [ -n "${GOOGLE_CLIENT_ID:-}" ]; then
  /usr/libexec/PlistBuddy -c "Set :GoogleClientID $GOOGLE_CLIENT_ID" "$APP/Info.plist"
fi

# Ad-hoc signing is enough for the simulator; a device build needs a real
# development identity and a provisioning profile with the APNs entitlement.
codesign --force --sign - --entitlements "$ROOT/Resources/Minus.entitlements" "$APP"

echo "Built $APP"
echo "Install:  xcrun simctl install booted \"$APP\""
echo "Launch:   xcrun simctl launch booted email.minus.app"
