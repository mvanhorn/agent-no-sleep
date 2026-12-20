#!/bin/bash
# Set SIGN_IDENTITY to a Developer ID Application identity for distribution.
set -euo pipefail
cd "$(dirname "$0")"

APP="build/Agent No Sleep.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O -target arm64-apple-macos13.0 Sources/*.swift -o "$APP/Contents/MacOS/AgentNoSleep"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
cp Resources/sleepbar-ctl Resources/install.sh Resources/uninstall.sh "$APP/Contents/Resources/"
chmod 755 "$APP/Contents/Resources/"*

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>dev.sleepbar.app</string>
  <key>CFBundleName</key><string>Agent No Sleep</string>
  <key>CFBundleDisplayName</key><string>Agent No Sleep</string>
  <key>CFBundleExecutable</key><string>AgentNoSleep</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleShortVersionString</key><string>2.1</string>
  <key>CFBundleVersion</key><string>3</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST

if [[ -n "${SIGN_IDENTITY:-}" ]]; then
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP"
else
  codesign --force --sign - "$APP"
fi
codesign --verify --strict "$APP"
echo "Built $APP"
