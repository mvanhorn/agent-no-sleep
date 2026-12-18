#!/bin/bash
# Builds "build/Sleep Bar.app" (ad-hoc signed).
set -euo pipefail
cd "$(dirname "$0")"

APP="build/Sleep Bar.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O -target arm64-apple-macos13.0 Sources/main.swift -o "$APP/Contents/MacOS/SleepBar"
cp Resources/sleepbar-ctl Resources/install.sh Resources/uninstall.sh "$APP/Contents/Resources/"
chmod 755 "$APP/Contents/Resources/"*

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>dev.sleepbar.app</string>
  <key>CFBundleName</key><string>Sleep Bar</string>
  <key>CFBundleDisplayName</key><string>Sleep Bar</string>
  <key>CFBundleExecutable</key><string>SleepBar</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>2.0</string>
  <key>CFBundleVersion</key><string>2</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP"
echo "Built $APP"
