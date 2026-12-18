#!/bin/bash
# Run as root to restore normal macOS sleep and remove Sleep Bar's helper.
set -euo pipefail
/usr/bin/pmset -a disablesleep 0
rm -f /etc/sudoers.d/sleepbar /Library/PrivilegedHelperTools/sleepbar-ctl
