#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
./build.sh
app='build/Agent No Sleep.app'
plutil -lint "$app/Contents/Info.plist"
test "$(plutil -extract CFBundleIconFile raw "$app/Contents/Info.plist")" = AppIcon
test -s "$app/Contents/Resources/AppIcon.icns"
swiftc -warnings-as-errors -D POWER_TESTS Sources/*.swift Tests/PowerTests.swift -o build/power-tests
build/power-tests
/bin/sh -n build/install.sh
/bin/sh -n build/uninstall.sh
/usr/sbin/visudo -cf build/rule
