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

# --- Conflict check -----------------------------------------------------------
#
# Several tools can write SMC fan keys, and only one of them should. Friday
# records F0Mn at startup and treats it as the factory floor; if another tool
# has already changed it, Friday would memorise *that* as stock and never
# restore the real default. Two controllers also simply fight, each overwriting
# the other's target.
#
# So this refuses to install alongside a known fan tool unless explicitly forced.

CONFLICTS=()
[ -d "/Applications/FanPilot.app" ] && CONFLICTS+=("FanPilot")
[ -d "/Applications/Macs Fan Control.app" ] && CONFLICTS+=("Macs Fan Control")
[ -d "/Applications/TG Pro.app" ] && CONFLICTS+=("TG Pro")
[ -d "/Applications/smcFanControl.app" ] && CONFLICTS+=("smcFanControl")

if [ ${#CONFLICTS[@]} -gt 0 ] && [ "${1:-}" != "--force" ]; then
    printf '%sAnother fan controller is installed:%s\n' "$YELLOW" "$RESET"
    for name in "${CONFLICTS[@]}"; do printf '  · %s\n' "$name"; done
    printf '\n'
    printf 'Friday reads the fan minimum at startup and remembers it as the factory\n'
    printf 'default. If one of these has already changed it, Friday would memorise the\n'
    printf "wrong value and never restore your fan properly. Two controllers also just\n"
    printf 'overwrite each other.\n\n'
    printf 'Quit and uninstall the other tool first, or run:\n'
    printf '  %s --force\n' "$0"
    printf '\n%sNothing was installed.%s\n' "$DIM" "$RESET"
    exit 1
fi

if [ ${#CONFLICTS[@]} -gt 0 ]; then
    printf '%sForcing install alongside: %s%s\n\n' "$YELLOW" "${CONFLICTS[*]}" "$RESET"
fi

printf '%sBuilding the helper%s\n' "$BOLD" "$RESET"

# Deliberately NOT through cool-build.sh. That guard waits for the Mac to cool
# before compiling, which is exactly backwards here: this is the tool that
# controls the fan, and refusing to install it because the machine is hot is
# the worst possible time to refuse. The helper is one small target that builds
# in a few seconds, so it still compiles politely — two jobs at low priority —
# but it never waits.
nice -n 10 swift build -j 2 -c release --product FridayFanHelper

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

    # A socket existing is not the same as a helper answering. The last install
    # left a crashing binary behind a perfectly good socket file, so the
    # protocol itself is exercised here before calling this a success.
    REPLY=$(printf 'VERSION\nSTATUS\n' | python3 -c '
import socket, sys
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.settimeout(5)
try:
    s.connect("/var/run/com.kirtan.friday.fan.sock")
    out = []
    for line in sys.stdin.read().splitlines():
        s.sendall((line + "\n").encode())
        out.append(s.recv(512).decode().strip())
    print(" | ".join(out))
except Exception as e:
    print(f"FAILED: {e}")
' 2>/dev/null)

    if [[ "$REPLY" == OK* ]]; then
        printf '%s✓%s Protocol check passed: %s\n' "$GREEN" "$RESET" "$REPLY"
    else
        printf '%s!%s Helper installed but not answering: %s\n' "$YELLOW" "$RESET" "${REPLY:-no reply}"
        printf '  Check: sudo tail -20 /var/log/friday-fan-helper.log\n'
        exit 1
    fi

    printf '%s%s%s\n' "$DIM" "$(sudo tail -2 /var/log/friday-fan-helper.log 2>/dev/null)" "$RESET"
    printf '\nFan control now appears in Friday'"'"'s panel.\n'
    printf 'To remove it:  Tools/uninstall-fan-helper.sh\n'
else
    printf '%s!%s Helper did not create its socket. Check the log:\n' "$YELLOW" "$RESET"
    printf '   sudo tail -20 /var/log/friday-fan-helper.log\n'
    exit 1
fi
