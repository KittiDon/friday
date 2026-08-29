#!/bin/bash
#
# Thermal-aware Swift build for a 2015 MacBook Air.
#
# This machine has two physical cores and one fan. A default `swift build`
# saturates all four threads and pushes the CPU die past 85 C, which is not a
# reasonable thing to do repeatedly to an eleven-year-old laptop. So:
#
#   1. refuse to start while it is already hot, and wait for it to cool
#   2. build on two jobs instead of four, at low priority
#   3. report what the build cost thermally
#
# Usage:  Tools/cool-build.sh [swift build arguments...]

set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

# Calibrated against this machine's measured idle floor, not a textbook number.
# With WindowServer and a browser-class app running, this Air sits at 78-84 C
# doing nothing, so demanding 70 C would simply stall forever. The guard exists
# to avoid *starting* a heavy build while already near the ~100 C throttle
# point, which is a different and achievable goal.
HOT_CEILING=${HOT_CEILING:-88}     # do not start a build above this (C)
COOL_TARGET=${COOL_TARGET:-82}     # once waiting, wait until it drops to this
MAX_WAIT=${MAX_WAIT:-180}          # give up waiting after this many seconds
JOBS=${JOBS:-2}                    # physical cores, not threads

PROBE=./.build/debug/FridayProbe
BOLD=$'\033[1m'; DIM=$'\033[2m'; RESET=$'\033[0m'
RED=$'\033[31m'; GREEN=$'\033[32m'; YELLOW=$'\033[33m'

# Reads "<temp> <rpm>". Returns empty if the probe is not built yet, in which
# case we simply build without the thermal guard rather than refusing to work.
read_sensors() {
    [ -x "$PROBE" ] || return 1
    local out
    out=$("$PROBE" --temp 2>/dev/null)
    # An older probe binary predating --temp prints its whole report instead.
    # Only accept the exact "<temp> <rpm>" shape; anything else means no guard.
    [[ "$out" =~ ^[0-9]+\.?[0-9]*[[:space:]]+[0-9]+\.?[0-9]*$ ]] || return 1
    printf '%s' "$out"
}

report() {
    local label=$1 sensors=$2
    [ -n "$sensors" ] || return
    local temp rpm colour
    temp=$(awk '{print $1}' <<<"$sensors")
    rpm=$(awk '{print $2}' <<<"$sensors")
    colour=$GREEN
    awk "BEGIN{exit !($temp >= 75)}" && colour=$YELLOW
    awk "BEGIN{exit !($temp >= 85)}" && colour=$RED
    printf '%s%-8s%s %s%.1f C%s   fan %s RPM\n' "$DIM" "$label" "$RESET" "$colour" "$temp" "$RESET" "$rpm"
}

start_sensors=$(read_sensors)

if [ -n "$start_sensors" ]; then
    start_temp=$(awk '{print $1}' <<<"$start_sensors")
    report "before" "$start_sensors"

    if awk "BEGIN{exit !($start_temp > $HOT_CEILING)}"; then
        printf '%s Too warm to start (%.1f C > %d C). Waiting for %d C...%s\n' \
               "$YELLOW" "$start_temp" "$HOT_CEILING" "$COOL_TARGET" "$RESET"
        waited=0
        while [ "$waited" -lt "$MAX_WAIT" ]; do
            sleep 10
            waited=$((waited + 10))
            current=$(read_sensors)
            current_temp=$(awk '{print $1}' <<<"$current")
            printf '\r%s  waiting %3ds — %.1f C%s' "$DIM" "$waited" "$current_temp" "$RESET"
            awk "BEGIN{exit !($current_temp <= $COOL_TARGET)}" && break
        done
        printf '\n'
    fi
fi

printf '%sBuilding%s  %d jobs, nice 10\n' "$BOLD" "$RESET" "$JOBS"
start_time=$SECONDS

nice -n 10 swift build -j "$JOBS" "$@"
status=$?

elapsed=$((SECONDS - start_time))
printf '\n%sFinished%s in %ds (exit %d)\n' "$BOLD" "$RESET" "$elapsed" "$status"
report "after" "$(read_sensors)"

exit $status
