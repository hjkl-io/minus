#!/usr/bin/env bash
# Builds the Mac app at ios/build/Minus-Mac.xcarchive: the phone's screens
# and logic, built for the Mac itself. Like archive.sh it needs no Apple
# credentials, so it also runs in CI; the real signing happens at export.
# The app is signed ad hoc here only to carry its entitlements. A Mac app
# sold through Apple must be sandboxed, so these are not the iPhone's.
# Requires macOS with Xcode and XcodeGen (`brew install xcodegen`).
#
# Usage: ./scripts/archive-mac.sh [build-number]
set -euo pipefail

BUILD_NUMBER="${1:-1}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT/App"

xcodegen generate
# The extensions must carry the same build number as the app.
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$ROOT/Resources/Info-Mac.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$ROOT/Resources/NotificationService-Mac-Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$ROOT/Resources/Widgets-Mac-Info.plist"
# The Google client is the builder's own, so the repository names none.
if [ -n "${GOOGLE_CLIENT_ID:-}" ]; then
  /usr/libexec/PlistBuddy -c "Set :GoogleClientID $GOOGLE_CLIENT_ID" "$ROOT/Resources/Info-Mac.plist"
fi

xcodebuild archive \
  -project Minus.xcodeproj \
  -scheme MinusEmailMac \
  -destination "generic/platform=macOS" \
  -archivePath "$ROOT/build/Minus-Mac.xcarchive" \
  CODE_SIGNING_ALLOWED=NO

APP="$ROOT/build/Minus-Mac.xcarchive/Products/Applications/Minus.app"
test -x "$APP/Contents/MacOS/Minus"
test -f "$APP/Contents/Resources/Assets.car"
# The layered icon is compiled into the catalog, not copied in as a folder.
if [ -e "$APP/Contents/Resources/AppIcon.icon" ]; then
  echo "AppIcon.icon was copied into the app instead of being compiled." >&2
  exit 1
fi
echo "What the catalog holds under AppIcon:"
xcrun --sdk macosx assetutil --info "$APP/Contents/Resources/Assets.car" \
  | grep -E '"(AssetType|Name|RenditionName)"' | grep -B1 -A1 -i "icon" | sort | uniq -c | sort -rn | head -40 || true
test -f "$APP/Contents/Resources/AppIcon.icns"

EXTENSION="$APP/Contents/PlugIns/MinusEmailNotifications.appex"
test -x "$EXTENSION/Contents/MacOS/MinusEmailNotifications"
WIDGETS="$APP/Contents/PlugIns/MinusEmailWidgets.appex"
test -x "$WIDGETS/Contents/MacOS/MinusEmailWidgets"

# The Keychain group the app shares with its extension is named after the
# team, which Xcode fills in when it signs. Nothing is signed by Xcode here,
# so the name is filled in by hand; export keeps it when it signs for real.
TEAM="${APPLE_TEAM_ID:-AAAAAAAAAA}"
SIGNING="$(mktemp -d)"
trap 'rm -rf "$SIGNING"' EXIT
entitlements() {
  sed "s/\$(AppIdentifierPrefix)/$TEAM./g" "$ROOT/Resources/$1" > "$SIGNING/$1"
  echo "$SIGNING/$1"
}
# Inside out: the app's signature covers the extensions'.
codesign --force --sign - --entitlements "$(entitlements Widgets-Mac.entitlements)" "$WIDGETS"
codesign --force --sign - --entitlements "$(entitlements NotificationService-Mac.entitlements)" "$EXTENSION"
codesign --force --sign - --entitlements "$(entitlements Minus-Mac.entitlements)" "$APP"
ENTITLEMENTS="$(codesign -d --entitlements - --xml "$APP" 2>/dev/null)"
case "$ENTITLEMENTS" in
  *app-sandbox*) ;;
  *) echo "The archived Mac app is not sandboxed." >&2; exit 1 ;;
esac
for SIGNED in "$APP" "$EXTENSION"; do
  case "$(codesign -d --entitlements - --xml "$SIGNED" 2>/dev/null)" in
    *"$TEAM.email.minus.app.alerts"*) ;;
    *) echo "$SIGNED does not name the shared Keychain group." >&2; exit 1 ;;
  esac
done
# And the group the widgets read what the app leaves them from.
for SIGNED in "$APP" "$WIDGETS"; do
  case "$(codesign -d --entitlements - --xml "$SIGNED" 2>/dev/null)" in
    *"$TEAM.email.minus.app.widgets"*) ;;
    *) echo "$SIGNED does not name the widgets' Keychain group." >&2; exit 1 ;;
  esac
done
echo "Archived $APP (build $BUILD_NUMBER)"
