#!/usr/bin/env bash
# Builds a device archive at ios/build/Minus.xcarchive without any Apple
# credentials, so it also runs in CI. The real signing happens at export.
# The app is signed ad hoc here only to carry its entitlements: an unsigned
# archive has none, and export would then drop push notifications.
# Requires macOS with Xcode and XcodeGen (`brew install xcodegen`).
#
# Usage: ./scripts/archive.sh [build-number]
set -euo pipefail

BUILD_NUMBER="${1:-1}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT/App"

xcodegen generate
# The extensions must carry the same build number as the app.
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$ROOT/Resources/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$ROOT/Resources/NotificationService-Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$ROOT/Resources/Widgets-Info.plist"
# The Google client is the builder's own, so the repository names none.
if [ -n "${GOOGLE_CLIENT_ID:-}" ]; then
  /usr/libexec/PlistBuddy -c "Set :GoogleClientID $GOOGLE_CLIENT_ID" "$ROOT/Resources/Info.plist"
fi

xcodebuild archive \
  -project Minus.xcodeproj \
  -scheme Minus \
  -destination "generic/platform=iOS" \
  -archivePath "$ROOT/build/Minus.xcarchive" \
  CODE_SIGNING_ALLOWED=NO

APP="$ROOT/build/Minus.xcarchive/Products/Applications/Minus.app"
test -x "$APP/Minus"
test -f "$APP/Assets.car"
# The layered icon is compiled into the catalog, not copied in as a folder.
if [ -e "$APP/AppIcon.icon" ]; then
  echo "AppIcon.icon was copied into the app instead of being compiled." >&2
  exit 1
fi
echo "What the catalog holds under AppIcon:"
xcrun --sdk macosx assetutil --info "$APP/Assets.car" \
  | grep -E '"(AssetType|Name|RenditionName)"' | grep -B1 -A1 -i "icon" | sort | uniq -c | sort -rn | head -40 || true
test -f "$APP/PrivacyInfo.xcprivacy"

EXTENSION="$APP/PlugIns/MinusEmailNotifications.appex"
test -x "$EXTENSION/MinusEmailNotifications"

WIDGETS="$APP/PlugIns/MinusEmailWidgets.appex"
test -x "$WIDGETS/MinusEmailWidgets"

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
codesign --force --sign - --entitlements "$(entitlements Widgets.entitlements)" "$WIDGETS"
codesign --force --sign - --entitlements "$(entitlements NotificationService.entitlements)" "$EXTENSION"
codesign --force --sign - --entitlements "$(entitlements Minus.entitlements)" "$APP"
ENTITLEMENTS="$(codesign -d --entitlements - --xml "$APP" 2>/dev/null)"
case "$ENTITLEMENTS" in
  *aps-environment*) ;;
  *) echo "The archived app has no push entitlement." >&2; exit 1 ;;
esac
# Both must name the group, or the extension cannot read the key the app
# keeps for sealed alerts.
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
