#!/bin/bash
# Builds dist/Wave.app (ad-hoc signed) and dist/Wave.dmg (drag-to-Applications).
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="Wave"                 # display name (keep in sync with Brand.name in Sources/WaveCore/Brand.swift)
EXEC_NAME="Wave"                # SwiftPM executable product
BUNDLE_ID="com.marklkasdorf.wave"
VERSION="1.5.1"
BUILD="9"
MIN_OS="14.0"

DIST="dist"
APP="$DIST/$APP_NAME.app"
DMG="$DIST/$APP_NAME.dmg"

echo "==> Building release binary"
swift build -c release --arch arm64 --arch x86_64
BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/$EXEC_NAME"

echo "==> Generating icon"
ICONSET="$DIST/AppIcon.iconset"
rm -rf "$DIST"; mkdir -p "$DIST"
swift Scripts/make-icon.swift "$ICONSET"
iconutil -c icns "$ICONSET" -o "$DIST/AppIcon.icns"
rm -rf "$ICONSET"

echo "==> Assembling $APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$EXEC_NAME"
mv "$DIST/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleExecutable</key><string>$EXEC_NAME</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>$APP_NAME</string>
    <key>CFBundleDisplayName</key><string>$APP_NAME</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD</string>
    <key>LSMinimumSystemVersion</key><string>$MIN_OS</string>
    <key>LSUIElement</key><true/>
    <key>NSCameraUsageDescription</key><string>Wave watches your hand to turn gestures into controls. Video never leaves your Mac.</string>
    <key>NSAppleEventsUsageDescription</key><string>Wave opens your panic website in Safari.</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSHumanReadableCopyright</key><string>Built by Mark Kasdorf.</string>
</dict>
</plist>
PLIST
plutil -lint "$APP/Contents/Info.plist"

echo "==> Embedding Sparkle updater"
./Scripts/embed-updater.sh "$APP" wave

echo "==> Signing"
# Sign the embedded Sparkle framework on its own first (its own code, not the app's stable
# identity). Deep-signing the outer app with a fixed custom requirement (below) invalidates
# nested code if it isn't already signed — same fix as the LTFI updater proof.
codesign --force --deep --sign - "$APP/Contents/Frameworks/Sparkle.framework"
# Stable identity so macOS keeps Camera/Accessibility permissions across updates.
./Scripts/setup-signing.sh
KC="$PWD/.signing/wave.keychain-db"
security unlock-keychain -p "$(cat .signing/keychain-password.txt)" "$KC"
if security find-identity -v -p codesigning "$KC" | grep -q "Wave Dev"; then
  codesign --force --deep --keychain "$KC" -s "Wave Dev" "$APP"
  echo "    signed with identity 'Wave Dev' (requirement pins the certificate)"
else
  # The self-signed cert isn't trusted yet (needs a one-time GUI approval: Scripts/trust-signing.sh).
  # Fallback: ad-hoc signature carrying a FIXED designated requirement, identical on every build.
  # Not --deep: the framework is already signed above, and --deep here would overwrite it with
  # this same custom requirement, which breaks nested code validation.
  codesign --force -s - -r="designated => identifier \"$BUNDLE_ID\"" "$APP"
  echo "    signed ad-hoc with fixed requirement (run Scripts/trust-signing.sh once for the real identity)"
fi
codesign --verify --deep --strict "$APP"
echo "    $(codesign -d -r- "$APP" 2>&1 | grep designated)"

echo "==> Creating $DMG"
STAGE="$(mktemp -d)"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"

echo "==> Done"
ls -lh "$DMG"
echo "$APP"
