#!/bin/bash
# Builds Recall and starts it from a macOS .app bundle.
# Local notification authorization requires this bundle identity; do not launch
# the raw SwiftPM executable when manually testing reminder delivery.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIGURATION="${1:-release}"

if [[ "$CONFIGURATION" != "debug" && "$CONFIGURATION" != "release" ]]; then
  echo "Usage: $0 [debug|release]" >&2
  exit 64
fi

cd "$ROOT_DIR"
swift build --configuration "$CONFIGURATION" --jobs 1
BIN_DIR="$(swift build --show-bin-path -c "$CONFIGURATION")"
EXECUTABLE="$BIN_DIR/RecallApp"
APP_BUNDLE="$ROOT_DIR/.build/Recall.app"
CONTENTS="$APP_BUNDLE/Contents"
ICON_SOURCE="$ROOT_DIR/Resources/AppIcon.icns"

if [[ ! -x "$EXECUTABLE" ]]; then
  echo "RecallApp executable was not produced at: $EXECUTABLE" >&2
  exit 1
fi

if [[ ! -s "$ICON_SOURCE" ]]; then
  echo "Recall app icon was not found at: $ICON_SOURCE" >&2
  exit 1
fi

rm -rf "$APP_BUNDLE"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"
cp "$EXECUTABLE" "$CONTENTS/MacOS/RecallApp"
cp "$ICON_SOURCE" "$CONTENTS/Resources/AppIcon.icns"
bash "$ROOT_DIR/scripts/compile-app-icon.sh" "$CONTENTS/Resources"

cat > "$CONTENTS/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh-Hans</string>
    <key>CFBundleDisplayName</key>
    <string>Recall</string>
    <key>CFBundleExecutable</key>
    <string>RecallApp</string>
    <key>CFBundleIdentifier</key>
    <string>im.recall.app</string>
    <key>CFBundleURLTypes</key>
    <array><dict><key>CFBundleURLName</key><string>Recall local evidence</string><key>CFBundleURLSchemes</key><array><string>recall</string></array></dict></array>
    <key>CFBundleIconFile</key>
    <string>AppIcon.icns</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Recall</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSCalendarsFullAccessUsageDescription</key>
    <string>仅在你开启“会前简报”后读取日程标题、时间和参会人，用于在会前汇总相关的本地记录。Recall 不会修改日历。</string>
    <key>NSServices</key>
    <array>
        <dict>
            <key>NSMenuItem</key>
            <dict><key>default</key><string>保存到 Recall</string></dict>
            <key>NSMessage</key>
            <string>saveToRecall</string>
            <key>NSPortName</key>
            <string>Recall</string>
            <key>NSSendTypes</key>
            <array><string>NSStringPboardType</string><string>public.utf8-plain-text</string></array>
            <key>NSRequiredContext</key>
            <dict/>
        </dict>
    </array>
</dict>
</plist>
PLIST

if [[ -s "$CONTENTS/Resources/Assets.car" ]]; then
  /usr/libexec/PlistBuddy -c 'Add :CFBundleIconName string AppIcon' "$CONTENTS/Info.plist"
fi

/usr/bin/plutil -lint "$CONTENTS/Info.plist" >/dev/null
# ScreenCaptureKit, TCC and UserNotifications associate consent with the app's
# designated requirement. A default ad hoc signature uses a changing code hash,
# so make the requirement depend only on Recall's stable Bundle identifier.
STABLE_REQUIREMENT='=designated => identifier "im.recall.app"'
/usr/bin/codesign --force --sign - --identifier im.recall.app --requirements="$STABLE_REQUIREMENT" "$CONTENTS/MacOS/RecallApp"
/usr/bin/codesign --force --sign - --identifier im.recall.app --requirements="$STABLE_REQUIREMENT" "$APP_BUNDLE"
/usr/bin/codesign --verify --deep --strict "$APP_BUNDLE"
# Make the "Save to Recall" Services entry visible without logging out.
/System/Library/CoreServices/pbs -update >/dev/null 2>&1 || true
open "$APP_BUNDLE"

echo "Started $APP_BUNDLE"
