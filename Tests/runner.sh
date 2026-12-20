#!/bin/bash
# Only the disposable macOS runner should exercise system power changes.
set -euo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted ]] || exit 1
rule="/private/etc/sudoers.d/agent-no-sleep-$(id -u)"
test ! -e "$rule"
trap 'sudo -n /bin/sh build/uninstall.sh' EXIT
sudo -n /bin/sh build/install.sh
sudo -n cmp "$rule" build/rule
test "$(stat -f '%Su:%Sg:%Lp' "$rule")" = root:wheel:440
for state in 1 0; do
    sudo -n /usr/bin/pmset -a disablesleep "$state"
    /usr/bin/pmset -g | grep -E "SleepDisabled[[:space:]]+$state$"
done
sudo -n /bin/sh build/uninstall.sh
test ! -e "$rule"
trap - EXIT
