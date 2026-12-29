#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
./build.sh
app='build/Agent No Sleep.app'
plutil -lint "$app/Contents/Info.plist"
test "$(plutil -extract CFBundleIconFile raw "$app/Contents/Info.plist")" = AppIcon
test -s "$app/Contents/Resources/AppIcon.icns"
cli="$app/Contents/MacOS/agent-no-sleep"
codesign --verify --strict "$cli"
test "$("$cli" --version)" = "agent-no-sleep $(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
"$cli" --help | grep 'agent-no-sleep' >/dev/null
"$cli" status --json > build/status.json
for field in configured sleepDisabled dimWhenClosed; do
    plutil -extract "$field" raw -expect bool build/status.json >/dev/null
done
if "$cli" --json on unexpected > build/invalid.out 2> build/invalid.err; then
    exit 1
else
    test "$?" = 64
fi
test ! -s build/invalid.out
plutil -extract error raw -expect string build/invalid.err >/dev/null
swiftc -warnings-as-errors -D POWER_TESTS Sources/Activity.swift Sources/T3.swift Sources/Power.swift Sources/main.swift Tests/PowerTests.swift Tests/ActivityTests.swift -o build/power-tests
build/power-tests
/bin/sh -n build/install.sh
/bin/sh -n build/uninstall.sh
/usr/sbin/visudo -cf build/rule
Tests/updates.sh
