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
    rm -rf "$work"
}
sudo -n dscl . -create "/Users/$account"
trap cleanup EXIT
sudo -n dscl . -create "/Users/$account" UniqueID "$uid"
sudo -n dscl . -create "/Users/$account" PrimaryGroupID 20
sudo -n dscl . -create "/Users/$account" UserShell /usr/bin/false
test "$(id -u "$account")" = "$uid"
cp build/power-tests "$work/generate"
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
if as_user /usr/bin/pmset -a disablesleep 0; then exit 1; fi
sudo -n /bin/sh ./install.sh
sudo -n cmp "$rule" ./expected-rule
test "$(stat -f '%Su:%Sg:%Lp' "$rule")" = root:wheel:440
if as_user /usr/bin/pmset -g; then exit 1; fi
for state in 1 0; do
    as_user /usr/bin/pmset -a disablesleep "$state"
    /usr/bin/pmset -g | grep -E "SleepDisabled[[:space:]]+$state$"
done
sudo -n /bin/sh ./uninstall.sh
test ! -e "$rule"
if as_user /usr/bin/pmset -a disablesleep 0; then exit 1; fi
