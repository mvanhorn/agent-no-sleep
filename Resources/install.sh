#!/bin/bash
# Run once as root (via the macOS admin password prompt) on first launch.
# Usage: install.sh <path-to-bundled-sleepbar-ctl> <username>
set -euo pipefail

SRC_CTL="$1"
USER_NAME="$2"
CTL=/Library/PrivilegedHelperTools/sleepbar-ctl
RULE=/etc/sudoers.d/sleepbar

if [[ ! "$USER_NAME" =~ ^[A-Za-z0-9._-]+$ ]]; then
  echo "invalid user name" >&2
  exit 1
fi

install -d -o root -g wheel -m 755 /Library/PrivilegedHelperTools
install -o root -g wheel -m 755 "$SRC_CTL" "$CTL"

tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT
printf '%s ALL=(root) NOPASSWD: %s on, %s off\n' "$USER_NAME" "$CTL" "$CTL" > "$tmp"
/usr/sbin/visudo -cf "$tmp" >/dev/null
install -o root -g wheel -m 440 "$tmp" "$RULE"

"$CTL" on
