#!/bin/bash
#
# Removes Friday's fan helper and puts the fan back to its stock curve.
#
# Usage:  Tools/uninstall-fan-helper.sh

set -uo pipefail

LABEL="com.kirtan.friday.fan-helper"
GREEN=$'\033[32m'; RESET=$'\033[0m'; BOLD=$'\033[1m'

printf '%sRemoving the fan helper%s — macOS will ask for your password.\n' "$BOLD" "$RESET"

# Booting it out sends SIGTERM, which is what makes it restore the stock fan
# floor on the way down.
sudo launchctl bootout "system/${LABEL}" 2>/dev/null || true

sudo rm -f "/Library/LaunchDaemons/${LABEL}.plist"
sudo rm -f /usr/local/libexec/friday-fan-helper
sudo rm -f /var/db/com.kirtan.friday.fan-stock
sudo rm -f /var/run/com.kirtan.friday.fan.sock

printf '%s✓%s Removed. The fan is back on its stock curve.\n' "$GREEN" "$RESET"
printf '  (A reboot also always restores it, whatever happens.)\n'
