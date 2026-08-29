# Friday

A menu bar utility toolkit for **Intel Macs**.

Inspired by [Vorssaint](https://github.com/vorssaintapp/vorssaint-utils), which is
Apple Silicon and macOS 14+ only. Friday targets the hardware that excludes — it was
built and tested on a 2015 MacBook Air (`MacBookAir7,2`, dual-core i5-5250U, 8 GB)
running macOS 15.7 Sequoia via OpenCore Legacy Patcher, with Command Line Tools and
no Xcode.

No accounts, no telemetry, no network. Everything runs locally.

## What it does

**Vitals** — CPU load per core, memory pressure, swap, disk, network rates, and live
SMC temperatures. Sensors are discovered by enumerating the SMC at runtime rather
than from a per-model table, so this works on any Intel Mac. Battery health, cycle
count and live wattage read straight from the battery controller.

**Fan floor** — raises the fan's *minimum* RPM. Apple's stock curve reacts slowly;
on this machine short bursts of load reach 90 °C+ while the fan is still near idle.
Friday only ever writes `F0Mn`, never `FS!`, so the SMC keeps its own curve and stays
free to spin faster. It cannot slow the fan down. Requires a small root helper.

**Windows** — snap to halves, thirds, quarters, corners, maximise, or move between
displays, on global shortcuts. Plus an ⌥Tab window switcher.

**Text** — screenshots and offline OCR (Vision, on-device), clipboard history with
search and pins, and trigger-based snippet expansion.

**Disk** — reclaim caches, logs and leftovers; uninstall an app along with its
containers, preferences and helpers. Everything moves to Trash. Nothing is ever
deleted outright.

**Audio** — mute individual apps. Uses a `CATapMutedWhenTapped` tap that is created
and never read, so there is no mixing and no per-sample CPU cost.

## Energy

This matters more than usual on an eleven-year-old dual-core laptop, so nothing owns
its own timer. A single scheduler samples at 1s with the panel open, 5s on mains, 15s
on battery, and stops entirely when the display sleeps. Friday idles at **0.0 % CPU
and ~30 MB**.

## Building

Requires only the Command Line Tools — no Xcode.

```sh
Tools/build-app.sh          # compiles and assembles build/Friday.app
```

Builds go through a thermal guard that refuses to start above 88 °C and compiles at
`nice -n 10` on two jobs, because sustained all-core work on this machine reaches
Tjmax (105 °C).

### One-time setup

```sh
Tools/make-signing-cert.sh     # stable signing identity, so permissions survive rebuilds
Tools/install-fan-helper.sh    # root helper for fan control (asks for your password)
```

Without the signing certificate, builds are ad-hoc signed and macOS re-prompts for
Accessibility on every rebuild.

## Permissions

| Permission | Needed for | Without it |
|---|---|---|
| Accessibility | Window snapping, switcher raising, snippets | Those features stay off |
| Screen Recording | Window *titles* in the switcher | Switcher lists apps, not windows |
| System Audio | Per-app mute | Muting fails |

Vitals, thermals and disk tools need no permissions at all.

## Diagnostics

`FridayProbe` prints everything Friday reads, without the GUI:

```sh
swift run FridayProbe            # full report
swift run FridayProbe --temp     # cheap: "<temp> <rpm>"
swift run FridayProbe --disk     # what the cleaner would reclaim
swift run FridayProbe --windows  # what the switcher can see
swift run FridayProbe --audio    # per-app audio tap feasibility
swift run FridayProbe --ocr FILE # Vision text recognition
```

## Licence

Written from scratch against Apple's frameworks. Vorssaint was used only as a
feature-list reference; none of its GPL source is included.
