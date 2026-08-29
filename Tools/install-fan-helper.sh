#!/bin/bash
#
# Installs Friday's fan helper as a LaunchDaemon.
#
# The helper needs root because writing SMC keys does. Keeping it in a separate
# tiny process means the main app never runs privileged.
#
# What it is allowed to do is deliberately narrow: set fan 0's minimum RPM
# within the range the hardware itself reports, and put it back. It never takes
# manual control of the fan, so the SMC's own thermal curve always remains in
# charge of the upper end.
#
# Usage:  Tools/install-fan-helper.sh

set -euo pipefail
cd "$(dirname "$0")/.." || exit 1

LABEL="com.kirtan.friday.fan-helper"
BINARY_DEST="/usr/local/libexec/friday-fan-helper"
PLIST_DEST="/Library/LaunchDaemons/${LABEL}.plist"

BOLD=$'\033[1m'; DIM=$'\033[2m'; RESET=$'\033[0m'
GREEN=$'\033[32m'; YELLOW=$'\033[33m'

printf '%sBuilding the helper%s\n' "$BOLD" "$RESET"
./Tools/cool-build.sh -c release --product FridayFanHelper

BINARY=".build/release/FridayFanHelper"
[ -x "$BINARY" ] || { echo "Helper binary missing at $BINARY" >&2; exit 1; }

printf '\n%sInstalling%s — macOS will ask for your password.\n' "$BOLD" "$RESET"
printf '%s  %s\n  %s%s\n' "$DIM" "$BINARY_DEST" "$PLIST_DEST" "$RESET"

# Stop an older copy before replacing the binary underneath it.
if sudo launchctl print "system/${LABEL}" >/dev/null 2>&1; then
    printf '%sstopping existing helper%s\n' "$DIM" "$RESET"
    sudo launchctl bootout "system/${LABEL}" 2>/dev/null || true
fi

sudo mkdir -p /usr/local/libexec
sudo cp "$BINARY" "$BINARY_DEST"
sudo chown root:wheel "$BINARY_DEST"
sudo chmod 755 "$BINARY_DEST"

sudo cp "Resources/${LABEL}.plist" "$PLIST_DEST"
sudo chown root:wheel "$PLIST_DEST"
sudo chmod 644 "$PLIST_DEST"

sudo launchctl bootstrap system "$PLIST_DEST"

printf '\n%sWaiting for the helper to come up...%s\n' "$DIM" "$RESET"
for _ in 1 2 3 4 5 6 7 8 9 10; do
    [ -S /var/run/com.kirtan.friday.fan.sock ] && break
    sleep 1
done

if [ -S /var/run/com.kirtan.friday.fan.sock ]; then
    printf '%s✓%s Fan helper is running.\n' "$GREEN" "$RESET"
    printf '%s%s%s\n' "$DIM" "$(sudo tail -2 /var/log/friday-fan-helper.log 2>/dev/null)" "$RESET"
    printf '\nFan control now appears in Friday'"'"'s panel.\n'
    printf 'To remove it:  Tools/uninstall-fan-helper.sh\n'
else
    printf '%s!%s Helper did not create its socket. Check the log:\n' "$YELLOW" "$RESET"
    printf '   sudo tail -20 /var/log/friday-fan-helper.log\n'
    exit 1
fi
