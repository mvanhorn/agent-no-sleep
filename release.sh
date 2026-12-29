#!/bin/bash
# Package a stapled, notarized build. This never publishes a release.
set -euo pipefail
cd "$(dirname "$0")"
app='build/Agent No Sleep.app'
plist="$app/Contents/Info.plist"
bin=build/sparkle/bin
account=dev.sleepbar.app
version=$(plutil -extract CFBundleShortVersionString raw "$plist")
base=https://github.com/mvanhorn/agent-no-sleep/releases
codesign --verify --deep --strict -R='anchor apple generic and identifier "dev.sleepbar.app" and certificate leaf[subject.OU] = "NM8VT393AR"' "$app"
xcrun stapler validate "$app"
spctl -a -t execute "$app"
if [[ "$("$bin/generate_keys" --account "$account" -p)" != "$(plutil -extract SUPublicEDKey raw "$plist")" ]]; then
    echo "Sparkle signing key is missing or does not match this build" >&2
    exit 1
fi

out=$(mktemp -d "$PWD/build/release-$version.XXXXXXXX")
archive="Agent-No-Sleep-$version.zip"
ditto -c -k --keepParent "$app" "$out/$archive"
"$bin/generate_appcast" --account "$account" --download-url-prefix "$base/download/v$version/" \
    --full-release-notes-url "$base" "$out"
feed="$out/appcast.xml"
"$bin/sign_update" --account "$account" --verify "$feed"
signature=$(xmllint --xpath 'string(//enclosure/@*[local-name()="edSignature"])' "$feed")
test -n "$signature"
"$bin/sign_update" --account "$account" --verify "$out/$archive" "$signature"
(cd "$out" && shasum -a 256 "$archive" appcast.xml > SHA256SUMS)
echo "Ready for v$version in $out"
