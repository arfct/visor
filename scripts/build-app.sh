#!/bin/sh
# Builds build/Visor.app from the Swift package.
#   scripts/build-app.sh            release build, ad hoc signature
#   SIGN_ID="Developer ID Application: …" scripts/build-app.sh   signed for notarization
set -eu
cd "$(dirname "$0")/.."

CONFIG="${CONFIG:-release}"
swift build -c "$CONFIG" --product Visor
BIN="$(swift build -c "$CONFIG" --show-bin-path)/Visor"

APP=build/Visor.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Visor"
cp App/visor-hook "$APP/Contents/Resources/visor-hook"
# The connect guide and the docs it links to, so an agent can read them without access to the repo.
mkdir -p "$APP/Contents/Resources/docs"
cp docs/connect.md docs/integrating.md docs/protocol.md "$APP/Contents/Resources/docs/"
cp App/Fonts/NotoEmoji.ttf App/Fonts/NotoEmoji-OFL.txt "$APP/Contents/Resources/"
cp App/Sounds/*.wav "$APP/Contents/Resources/"
VERSION="$(git describe --tags --always 2>/dev/null || echo 0)"
# The app icon (App/Visor.icon, an Icon Composer bundle) as Assets.car and
# Visor.icns; actool's partial Info.plist names them, the keys added below.
xcrun actool App/Visor.icon --compile "$APP/Contents/Resources" --app-icon Visor \
  --platform macosx --minimum-deployment-target 26.0 \
  --output-partial-info-plist "$(mktemp -d)/icon.plist" >/dev/null

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.artifact.visor</string>
  <key>CFBundleName</key><string>Visor</string>
  <key>CFBundleIconFile</key><string>Visor</string>
  <key>CFBundleIconName</key><string>Visor</string>
  <key>CFBundleExecutable</key><string>Visor</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>RevisionRelay</key><string>https://feedback.artifact.com</string>
  <key>LSUIElement</key><true/>
  <key>NSUserNotificationAlertStyle</key><string>alert</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key><string>com.artifact.visor</string>
      <key>CFBundleURLSchemes</key><array><string>visor</string></array>
    </dict>
  </array>
</dict>
</plist>
EOF

codesign --force --options runtime --sign "${SIGN_ID:--}" "$APP"
echo "$APP"
