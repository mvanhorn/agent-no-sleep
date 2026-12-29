#!/bin/bash
# Set SIGN_IDENTITY to a Developer ID Application identity for distribution.
set -euo pipefail
cd "$(dirname "$0")"

mkdir -p build
archive=build/Sparkle-2.11.1.tar.xz
digest=d1ab0b72bb04127d1bc3c530a65521a69399149c772d18937e4b5a18a73ade98
if [[ ! -f "$archive" ]]; then
  curl -fsSL --retry 3 "https://github.com/sparkle-project/Sparkle/releases/download/2.11.1/${archive##*/}" -o "$archive.tmp"
  mv "$archive.tmp" "$archive"
fi
echo "$digest  $archive" | shasum -a 256 -c -
rm -rf build/sparkle
mkdir build/sparkle
tar -xf "$archive" -C build/sparkle ./Sparkle.framework ./bin ./LICENSE

APP="build/Agent No Sleep.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
framework="$APP/Contents/Frameworks/Sparkle.framework"
ditto build/sparkle/Sparkle.framework "$framework"
cp build/sparkle/LICENSE "$APP/Contents/Resources/Sparkle-LICENSE.txt"

swiftc -O -target arm64-apple-macos13.0 -F build/sparkle \
  -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
  Sources/*.swift -o "$APP/Contents/MacOS/AgentNoSleep"
CLI="$APP/Contents/MacOS/agent-no-sleep"
swiftc -O -target arm64-apple-macos13.0 Sources/Power.swift Sources/Activity.swift CLI/main.swift -o "$CLI"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"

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
  <key>CFBundleShortVersionString</key><string>2.3.1</string>
  <key>CFBundleVersion</key><string>7</string>
  <key>SUFeedURL</key><string>https://github.com/mvanhorn/agent-no-sleep/releases/latest/download/appcast.xml</string>
  <key>SUPublicEDKey</key><string>ooLnx7b+aiAWsstLsqGz+pNvfFqWbYeb7uvZ2iS5gps=</string>
  <key>SURequireSignedFeed</key><true/>
  <key>SURequireFeedBundleIdentifier</key><true/>
  <key>SUVerifyUpdateBeforeExtraction</key><true/>
  <key>SUEnableAutomaticChecks</key><true/>
  <key>SUScheduledCheckInterval</key><integer>86400</integer>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST

if [[ -n "${SIGN_IDENTITY:-}" ]]; then
  sign=(codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY")
  nested="$framework/Versions/B"
  "${sign[@]}" "$nested/XPCServices/Installer.xpc"
  "${sign[@]}" --preserve-metadata=entitlements "$nested/XPCServices/Downloader.xpc"
  "${sign[@]}" "$nested/Autoupdate"
  "${sign[@]}" "$nested/Updater.app"
  "${sign[@]}" "$framework"
  "${sign[@]}" "$CLI"
  "${sign[@]}" "$APP"
else
  codesign --force --sign - "$CLI"
  codesign --force --sign - "$APP"
fi
codesign --verify --deep --strict "$APP"
echo "Built $APP"
