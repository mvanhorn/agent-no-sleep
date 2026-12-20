#!/bin/bash
# Only the disposable macOS runner should exercise system power changes.
set -euo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted ]] || exit 1
# The hosted runner already has unrestricted sudo. Give the app its own
# standard account and prove that only its two commands become available.
account=ans_ci_test
uid=53121
if id "$account" >/dev/null 2>&1 || id "$uid" >/dev/null 2>&1; then exit 1; fi
rule="/private/etc/sudoers.d/agent-no-sleep-$uid"
test ! -e "$rule"
work=$(mktemp -d /private/tmp/ans-ci.XXXXXXXX)
cleanup() {
    if [[ -f "$rule" ]]; then sudo -n /bin/sh "$work/uninstall.sh"; fi
    sudo -n dscl . -delete "/Users/$account"
    sudo -n /bin/rm -rf "$work"
}
sudo -n dscl . -create "/Users/$account"
trap cleanup EXIT
sudo -n dscl . -create "/Users/$account" UniqueID "$uid"
sudo -n dscl . -create "/Users/$account" PrimaryGroupID 20
sudo -n dscl . -create "/Users/$account" UserShell /usr/bin/false
mkdir "$work/home"
sudo -n chown "$uid":staff "$work/home"
sudo -n dscl . -create "/Users/$account" NFSHomeDirectory "$work/home"
test "$(id -u "$account")" = "$uid"
cp build/power-tests "$work/generate"
cp "build/Agent No Sleep.app/Contents/MacOS/agent-no-sleep" "$work/agent-no-sleep"
chmod 755 "$work" "$work/generate"
cd "$work"
generate() {
    sudo -n -u "$account" ./generate "$1"
}
generate install > install.sh
generate uninstall > uninstall.sh
generate rule > expected-rule
as_user() {
    sudo -n -u "$account" /usr/bin/sudo -n -k "$@"
}
cli() {
    sudo -n -H -u "$account" ./agent-no-sleep "$@"
}
expect_no_setup() {
    if cli on --json 2> error.json; then exit 1; else test "$?" = 77; fi
    plutil -extract error raw -expect string error.json | grep setup >/dev/null
}
expect_no_setup
sudo -n -H -u "$account" ./generate authorize
test ! -e "$rule"
if as_user /usr/bin/pmset -a disablesleep 0; then exit 1; fi
sudo -n /bin/sh ./install.sh
if cli remove-permission --json 2> error.json; then exit 1; else test "$?" = 77; fi
plutil -extract error raw -expect string error.json | grep 'Administrator command failed' >/dev/null
sudo -n cmp "$rule" ./expected-rule
test "$(stat -f '%Su:%Sg:%Lp' "$rule")" = root:wheel:440
if as_user /usr/bin/pmset -g; then exit 1; fi
for mode in on off; do
    if [[ "$mode" == on ]]; then state=1; else state=0; fi
    cli "$mode"
    /usr/bin/pmset -g | grep -E "SleepDisabled[[:space:]]+$state$"
    cli status --json | jq -e --arg mode "$mode" '.configured and (.sleepDisabled == ($mode == "on"))'
    cli dim "$mode" --json | jq -e --arg mode "$mode" '.dimWhenClosed == ($mode == "on")'
    cli status --json | jq -e --arg mode "$mode" '.dimWhenClosed == ($mode == "on")'
done
# A command that cannot acquire the lock must leave the Mac and preference off.
sudo -n -H -u "$account" ./generate contend
cli status --json | jq -e '.sleepDisabled == false'
test "$(sudo -n -H -u "$account" /usr/bin/defaults read dev.sleepbar.app neverSleep)" = 0
# Both writers must report their own verified result. Whichever finishes last
# must leave the stored preference consistent with the Mac's actual setting.
cli on --json > on.json &
on_pid=$!
cli off --json > off.json &
off_pid=$!
wait "$on_pid"
wait "$off_pid"
jq -e '.sleepDisabled == true' on.json
jq -e '.sleepDisabled == false' off.json
saved=$(sudo -n -H -u "$account" /usr/bin/defaults read dev.sleepbar.app neverSleep)
[[ "$saved" == 0 || "$saved" == 1 ]]
/usr/bin/pmset -g | grep -E "SleepDisabled[[:space:]]+$saved$"
sudo -n /bin/sh ./uninstall.sh
test ! -e "$rule"
expect_no_setup
if as_user /usr/bin/pmset -a disablesleep 0; then exit 1; fi
