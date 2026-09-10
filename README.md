# Friday

A menu bar utility toolkit for **Intel Macs**.

Inspired by [Vorssaint](https://github.com/vorssaintapp/vorssaint-utils), which is
Apple Silicon and macOS 14+ only. Friday targets the hardware that excludes — it was
built and tested on a 2015 MacBook Air (`MacBookAir7,2`, dual-core i5-5250U, 8 GB)
running macOS 15.7 Sequoia via OpenCore Legacy Patcher, with Command Line Tools and
no Xcode.

No accounts, no telemetry, no network. Everything runs locally.

## What it does

**Vitals** — CPU load per core, memory pressure, swap, disk, network rates with a
built-in connection test, and live
SMC temperatures. Sensors are discovered by enumerating the SMC at runtime rather
than from a per-model table, so this works on any Intel Mac. Battery health, cycle
count and live wattage read straight from the battery controller.

**Fan floor** — raises the fan's *minimum* RPM. **Only install this if no other fan
tool is present.** FanPilot, Macs Fan Control, TG Pro and smcFanControl all write the
same SMC keys; Friday records the fan minimum at startup as the factory default, so if
another tool has already changed it Friday would memorise the wrong value and never
restore properly. The installer refuses to run alongside one unless forced. Apple's stock curve reacts slowly;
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

**Audio** — per-app volume and mute. Muting uses a `CATapMutedWhenTapped` tap that is
created and never read, so it costs nothing at all. Any level other than 100% builds a
real pipeline — tap, private aggregate device, and an IOProc that scales the audio —
which measures **0.40 % of one core** per adjusted app in a release build. Returning a
slider to 100% tears the pipeline down again.

**Alerts** — warns on sustained heat, memory pressure, low disk and low battery, and
detects *stuck processes*: anything holding more than 35 % of the CPU for five
consecutive minutes. That last one exists because of a real incident on this machine —
a wedged `corespeechd` held 57 % of the CPU for twenty-nine hours, sat the Mac at
98–104 °C, and nothing in macOS surfaced it. Restarting it dropped the machine 22 °C.

**Quick tools** — keep awake on a power assertion, plus one-click toggles for
appearance, hidden files, Trash, screen lock, display sleep, ejecting disks, and
restarting Finder or the Dock. ⌥⌘V pastes without formatting and puts the rich
original back on the clipboard afterwards.

## Energy

This matters more than usual on an eleven-year-old dual-core laptop, so nothing owns
its own timer. A single scheduler samples at 1s with the panel open, 5s on mains, 15s
on battery, and stops entirely when the display sleeps. Friday idles at **0.0 % CPU
and ~30 MB**.

## Building

Requires only the Command Line Tools — no Xcode.

```sh
Tools/build-app.sh            # debug build, for development
Tools/build-app.sh --release  # what you should actually run
```

Use the release build. The audio gain pipeline is twelve times cheaper optimised
(0.40 % of one core versus 4.77 %), which is the difference between a feature worth
using on this hardware and one that is not.

Builds go through a thermal guard that refuses to start above 88 °C and compiles at
`nice -n 10` on two jobs, because sustained all-core work on this machine reaches
Tjmax (105 °C).

### One-time setup

Run these **from the Friday directory**:

```sh
cd ~/Desktop/"Claude code"/Friday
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
| System Audio | Per-app volume and mute | Audio control fails |

Settings live in the panel: what the menu bar shows, alert thresholds, stuck-process
detection, and start-at-login.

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
swift run FridayProbe --gain     # builds a real gain pipeline and measures its cost
swift run FridayProbe --alerts   # drives every alert rule and shows detector input
swift run FridayProbe --cleanurl # tracker-stripping test suite, both directions
swift run FridayProbe --speed    # real connection test
swift run FridayProbe --fan      # fan hardware, derived mode, menu bar glyphs
```

### Testing fan control without root

The helper can serve its protocol against real SMC *reads* while never writing and
never needing root, so the client conversation is verifiable before the privileged
install rather than after it:

```sh
swift run FridayFanHelper --dry-run --socket /tmp/fridayfan.sock &
swift run FridayProbe --fanproto /tmp/fridayfan.sock
```

## Licence

Written from scratch against Apple's frameworks. Vorssaint was used only as a
feature-list reference; none of its GPL source is included.
