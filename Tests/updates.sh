#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app='build/Agent No Sleep.app'
plist="$app/Contents/Info.plist"
test "$(plutil -extract SUFeedURL raw "$plist")" = https://github.com/mvanhorn/agent-no-sleep/releases/latest/download/appcast.xml
test "$(plutil -extract SURequireSignedFeed raw "$plist")" = true
test "$(plutil -extract SURequireFeedBundleIdentifier raw "$plist")" = true
test "$(plutil -extract SUVerifyUpdateBeforeExtraction raw "$plist")" = true
test "$(plutil -extract SUPublicEDKey raw "$plist" | base64 -D | wc -c)" -eq 32
test -x "$app/Contents/Frameworks/Sparkle.framework/Autoupdate"
otool -L "$app/Contents/MacOS/AgentNoSleep" | grep '@rpath/Sparkle.framework/' >/dev/null

work=$(mktemp -d "$PWD/build/update-test.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
probe="$work/Probe.app"
ditto "$app" "$probe"
plist="$probe/Contents/Info.plist"
swiftc -warnings-as-errors -F build/sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
    Sources/Updates.swift Tests/UpdateProbe.swift -o "$probe/Contents/MacOS/AgentNoSleep"
# Exercise real Sparkle tooling without touching the release Keychain or app preferences.
swift -e 'import Foundation
import CryptoKit
let key = Curve25519.Signing.PrivateKey()
try key.rawRepresentation.base64EncodedData().write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
print(key.publicKey.rawRepresentation.base64EncodedString())' "$work/key" > "$work/public"
plutil -replace CFBundleIdentifier -string "dev.sleepbar.probe.$(uuidgen)" "$plist"
plutil -replace SUPublicEDKey -string "$(cat "$work/public")" "$plist"
mkdir "$work/feed"
feed="$work/feed/appcast.xml"
codesign -fs - "$probe"
ditto -c -k --keepParent "$probe" "$work/feed/Probe.zip"
bin=build/sparkle/bin
"$bin/generate_appcast" --ed-key-file "$work/key" --download-url-prefix https://example.com/ \
    --full-release-notes-url https://example.com/releases "$work/feed"
"$bin/sign_update" --ed-key-file "$work/key" --verify "$feed"
signature=$(xmllint --xpath 'string(//enclosure/@*[local-name()="edSignature"])' "$feed")
"$bin/sign_update" --ed-key-file "$work/key" --verify "$work/feed/Probe.zip" "$signature"
version=$(plutil -extract CFBundleVersion raw "$plist")
plutil -replace CFBundleVersion -string 1 "$plist"
python3 - "$work" "$version" <<'PY'
import functools, http.server, subprocess, sys, threading
work, version = sys.argv[1:]
probe = work + "/Probe.app"
handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=work + "/feed")
with http.server.HTTPServer(("127.0.0.1", 0), handler) as server:
    url = f"http://127.0.0.1:{server.server_port}/appcast.xml"
    subprocess.run(["plutil", "-replace", "SUFeedURL", "-string", url, probe + "/Contents/Info.plist"], check=True)
    subprocess.run(["codesign", "-fs", "-", probe], check=True)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    subprocess.run([probe + "/Contents/MacOS/AgentNoSleep", version], check=True, timeout=20)
PY
sed -i '' 's|https://example.com/Probe.zip|https://example.org/Probe.zip|' "$feed"
grep -q 'https://example.org/Probe.zip' "$feed"
if "$bin/sign_update" --ed-key-file "$work/key" --verify "$feed" >/dev/null 2>&1; then
    echo "Modified feed passed validation" >&2
    exit 1
fi
echo "Modified feed rejected"
