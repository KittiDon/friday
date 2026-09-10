import Foundation
import SMCKit
import FridayMetrics
import FridayCore
import CoreAudio
import CoreGraphics
import AppKit

// A command line harness for everything Friday reads from the hardware.
// It exists so each sampler can be checked against the system's own tools
// without launching the GUI.

// `--temp` is a deliberately cheap path: it reads three known keys instead of
// enumerating all 600-odd, so build scripts can poll it without adding load to
// a machine that is already too warm.
// `--fanproto <socket>` exercises the client/helper conversation end to end
// against a dry-run helper, so the protocol is proven before the privileged
// install rather than after it.
if let index = CommandLine.arguments.firstIndex(of: "--fanproto"),
   index + 1 < CommandLine.arguments.count {
    let path = CommandLine.arguments[index + 1]
    let client = FanClient(socketPath: path)

    guard client.connect() else {
        print("\u{001B}[31mcould not connect\u{001B}[0m to \(path)")
        exit(1)
    }
    print("connected to \(path)\n")

    func show(_ label: String) -> Bool {
        guard let status = client.status() else {
            print("  \u{001B}[31m\(label): no status\u{001B}[0m")
            return false
        }
        print(String(
            format: "  %@ mode=%@ floor=%.0f actual=%.0f (stock %.0f, max %.0f)",
            label.padding(toLength: 14, withPad: " ", startingAt: 0),
            status.mode.rawValue, status.currentFloor, status.actualRPM,
            status.stockMinimum, status.maximum
        ))
        return true
    }

    @discardableResult
    func expect(_ mode: FanMode, _ label: String) -> Bool {
        guard let status = client.status() else { return false }
        let matched = status.mode == mode
        let mark = matched ? "\u{001B}[32m✓\u{001B}[0m" : "\u{001B}[31m✗\u{001B}[0m"
        print("  \(mark) \(label) reads back as \(status.mode.rawValue), floor \(Int(status.currentFloor))")
        return matched
    }

    var ok = show("initial:")
    print("")
    ok = client.setMode(.max) && ok
    ok = expect(.max, "after set max: ") && ok
    ok = client.setMode(.auto) && ok
    ok = expect(.auto, "after set auto:") && ok

    client.disconnect()
    print("\n\(ok ? "\u{001B}[32mprotocol OK\u{001B}[0m" : "\u{001B}[31mprotocol FAILED\u{001B}[0m")")
    exit(ok ? 0 : 1)
}

// `--fan` reports what the fan controller sees and which mode it derives, plus
// whether the menu bar glyphs actually resolve on this macOS.
if CommandLine.arguments.contains("--fan") {
    let smc = SMCConnection()
    guard (try? smc.open()) != nil else {
        print("SMC unavailable")
        exit(1)
    }
    defer { smc.close() }

    guard let controller = SMCFanController(connection: smc, index: 0) else {
        print("no controllable fan")
        exit(1)
    }

    print("fan hardware:")
    print(String(format: "  stock minimum: %.0f RPM", controller.stockMinimum))
    print(String(format: "  maximum:       %.0f RPM", controller.maximum))
    if let status = controller.status() {
        print(String(format: "  actual:        %.0f RPM", status.actualRPM))
        print(String(format: "  current floor: %.0f RPM", status.currentFloor))
        print("  derived mode:  \u{001B}[1m\(status.mode.title)\u{001B}[0m — \(status.mode.detail)")
    }

    print("\nwhat each mode would write to F0Mn:")
    for mode in FanMode.allCases {
        let value = mode == .max ? controller.maximum : controller.stockMinimum
        print(String(format: "  %-5@ -> %.0f RPM", mode.title as NSString, value))
    }

    print("\nmenu bar glyphs:")
    for name in ["fan", "fan.fill", "wind"] {
        let exists = NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
        let mark = exists ? "\u{001B}[32m✓\u{001B}[0m" : "\u{001B}[31m✗\u{001B}[0m"
        print("  \(mark) \(name)")
    }

    print("\nhelper: \(FanClient.isHelperInstalled ? "installed" : "not installed — modes cannot be applied")")
    exit(0)
}

// `--speed` runs the real connection test against Cloudflare's endpoints.
if CommandLine.arguments.contains("--speed") {
    // All three measurements return Mbps or ms, so this need not be generic —
    // and a class cannot be nested inside a generic function anyway.
    final class ResultBox: @unchecked Sendable {
        var value: Double?
        var error: Error?
        var finished = false
    }

    func measure(_ label: String, _ work: @escaping () async throws -> Double) -> Double? {
        let box = ResultBox()

        Task.detached {
            do { box.value = try await work() }
            catch { box.error = error }
            box.finished = true
        }

        // Spin the run loop rather than blocking on a semaphore. Blocking the
        // main thread deadlocks anything the async work needs from it — the
        // same mistake that hung the OCR probe.
        let deadline = Date().addingTimeInterval(40)
        while !box.finished && Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }

        guard box.finished else {
            print("  \(label): \u{001B}[31mtimed out\u{001B}[0m")
            return nil
        }
        if let error = box.error {
            print("  \(label): \u{001B}[31mfailed\u{001B}[0m — \(error.localizedDescription)")
            return nil
        }
        return box.value
    }

    print("testing connection...\n")
    if let latency = measure("latency", { try await SpeedTest.measureLatency() }) {
        print(String(format: "  latency:  %.0f ms", latency))
    }
    if let down = measure("download", { try await SpeedTest.measureDownload() }) {
        print(String(format: "  download: %.1f Mbps", down))
    }
    if let up = measure("upload", { try await SpeedTest.measureUpload() }) {
        print(String(format: "  upload:   %.1f Mbps", up))
    }
    exit(0)
}

// `--cleanurl` checks tracker stripping, including the links that must be left
// alone. Removing the wrong parameter silently breaks a URL, so the negative
// cases matter more than the positive ones.
if CommandLine.arguments.contains("--cleanurl") {
    let cases: [(input: String, shouldChange: Bool, note: String)] = [
        ("https://example.com/p?utm_source=news&utm_medium=email&id=42", true, "utm_* removed, id kept"),
        ("https://shop.com/item?fbclid=ABC123", true, "fbclid removed, no query left"),
        ("https://youtube.com/watch?v=dQw4w9WgXcQ", false, "video id must survive"),
        ("https://google.com/search?q=swift+smc", false, "search query must survive"),
        ("https://site.com/a?utm_campaign=x&gclid=y&page=3", true, "two trackers, page kept"),
        ("https://plain.example.com/page", false, "nothing to do"),
        ("not a url at all", false, "ignored"),
        ("ftp://files.example.com/x?utm_source=a", false, "non-http left alone")
    ]

    var passed = 0
    for item in cases {
        let cleaned = CleanURL.clean(item.input)
        let changed = cleaned != nil
        let ok = changed == item.shouldChange
        if ok { passed += 1 }
        let mark = ok ? "\u{001B}[32m✓\u{001B}[0m" : "\u{001B}[31m✗\u{001B}[0m"
        print("\(mark) \(item.note)")
        print("    in:  \(item.input)")
        if let cleaned { print("    out: \(cleaned)") }
    }
    print("\n\(passed)/\(cases.count) passed")
    exit(passed == cases.count ? 0 : 1)
}

// `--alerts` drives the alert monitor with synthetic vitals, confirming each
// rule fires, and shows the live input the runaway detector works from.
if CommandLine.arguments.contains("--alerts") {
    // Top-level probe code runs on the main thread, so this is a statement of
    // fact rather than a workaround — and unlike a semaphore it cannot deadlock.
    MainActor.assumeIsolated {
        let settings = FridaySettings()
        let monitor = AlertMonitor()

        @MainActor func check(_ label: String, _ build: (inout Vitals) -> Void) {
            var vitals = Vitals()
            build(&vitals)
            monitor.evaluate(vitals: vitals, settings: settings)
            let fired = monitor.alerts.filter { !$0.id.hasPrefix("runaway") }
            let mark = fired.isEmpty ? "\u{001B}[31mno alert\u{001B}[0m" : "\u{001B}[32m\(fired[0].title)\u{001B}[0m"
            print("  \(label.padding(toLength: 26, withPad: " ", startingAt: 0)) \(mark)")
            for alert in fired { print("      \(alert.detail)") }
        }

        print("thresholds: \(Int(settings.temperatureThreshold)) C, \(Int(settings.lowDiskThreshold)) GB free\n")
        print("rule checks:")
        check("hot CPU (99 C)") { $0.cpuTemperature = 99 }
        check("normal CPU (70 C)") { $0.cpuTemperature = 70 }
        check("memory pressure warning") {
            $0.memory = MemorySample(
                total: 8_000_000_000, active: 4_000_000_000, inactive: 0,
                wired: 2_000_000_000, compressed: 1_000_000_000, free: 100_000_000,
                swapUsed: 3_000_000_000, swapTotal: 4_000_000_000, pressure: .warning
            )
        }
        check("low disk (3 GB free)") {
            $0.disk = DiskSample(total: 112_000_000_000, available: 3_000_000_000)
        }
        check("low battery (6%)") {
            $0.battery = BatterySample(
                charge: 0.06, isCharging: false, isPluggedIn: false, cycleCount: 366,
                designCapacity: 7150, currentMaxCapacity: 6281, temperature: 31,
                voltage: 7.8, amperage: -2.0, timeRemaining: 480
            )
        }

        print("\nlive process sample (runaway detector input):")
        for sample in AlertMonitor.topProcesses().prefix(5) {
            // %s expects a C string; a Swift String there reads garbage and crashes.
            let cpu = String(format: "%6.1f%%", sample.cpu)
            let elapsed = sample.elapsed.padding(toLength: 12, withPad: " ", startingAt: 0)
            print("  \(cpu)  \(elapsed)  \(sample.name)")
        }
        print("\n  a process needs >35% for 5 consecutive minute-scans to be flagged")
    }
    exit(0)
}

// `--gain` builds a real gain pipeline on a live audio process and measures
// what it costs. Creating a tap proves the API works; this proves the mixer is
// actually usable on a 1.6 GHz dual-core, which is a different question.
if CommandLine.arguments.contains("--gain") {
    guard #available(macOS 14.2, *) else {
        print("needs macOS 14.2")
        exit(1)
    }

    let candidates = AudioProcessList.current(playingOnly: true)
    let targets = candidates.isEmpty ? AudioProcessList.current(playingOnly: false) : candidates
    guard let target = targets.first else {
        print("no audio process to test")
        exit(1)
    }

    print("target: \(target.name)  (\(target.bundleID))")
    print("playing: \(target.isPlaying)")

    func cpuSeconds() -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
        let user = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1_000_000
        let system = Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1_000_000
        return user + system
    }

    print("\nbuilding pipeline at 50% gain...")
    let before = cpuSeconds()
    let started = Date()

    guard let pipeline = ProcessGainPipeline(process: target.id, name: target.name, gain: 0.5) else {
        print("\u{001B}[31mPIPELINE FAILED\u{001B}[0m — could not build tap + aggregate device + IOProc")
        exit(1)
    }
    print("\u{001B}[32mPIPELINE RUNNING\u{001B}[0m")

    let seconds = 6.0
    Thread.sleep(forTimeInterval: seconds)
    pipeline.gain = 1.5
    Thread.sleep(forTimeInterval: 2.0)

    let elapsed = Date().timeIntervalSince(started)
    let consumed = cpuSeconds() - before
    pipeline.cleanUp()

    print("torn down cleanly")
    print(String(format: "\nCPU consumed: %.3f s over %.1f s wall = %.2f%% of one core",
                 consumed, elapsed, consumed / elapsed * 100))
    exit(0)
}

// `--windows` checks what the switcher can actually see. Window *titles* need
// Screen Recording permission on modern macOS; without it the list degrades to
// application names, which is worth knowing explicitly rather than discovering.
if CommandLine.arguments.contains("--windows") {
    // Stage-by-stage counts, so a wrong filter is visible rather than inferred.
    let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
    let raw = (CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]]) ?? []
    print("raw entries:        \(raw.count)")

    let layerZero = raw.filter { ($0[kCGWindowLayer as String] as? Int) == 0 }
    print("layer == 0:         \(layerZero.count)")

    var bigEnough = 0
    for entry in layerZero {
        guard let dictionary = entry[kCGWindowBounds as String] as? [String: Any] else { continue }
        let width = dictionary["Width"] as? CGFloat ?? 0
        let height = dictionary["Height"] as? CGFloat ?? 0
        if width > 120 && height > 80 { bigEnough += 1 }
    }
    print("large enough:       \(bigEnough)")
    print("distinct layers:    \(Set(raw.compactMap { $0[kCGWindowLayer as String] as? Int }).sorted())")
    print("")

    let switcher = WindowSwitcher()
    let windows = switcher.windows()
    print("windows visible: \(windows.count)")
    var withTitles = 0
    for window in windows {
        let hasTitle = !window.title.isEmpty
        if hasTitle { withTitles += 1 }
        let mark = hasTitle ? "\u{001B}[32m+\u{001B}[0m" : "\u{001B}[33m-\u{001B}[0m"
        print("  \(mark) \(window.appName.padding(toLength: 22, withPad: " ", startingAt: 0)) \(window.displayTitle)")
    }
    print("")
    if withTitles == 0 && !windows.isEmpty {
        print("\u{001B}[33mNo window titles available\u{001B}[0m — needs Screen Recording permission.")
        print("The switcher still works, but lists apps rather than windows.")
    } else {
        print("\(withTitles) of \(windows.count) windows reported a title.")
    }
    exit(0)
}

// `--ocr <file>` checks Vision text recognition against a known image.
if let index = CommandLine.arguments.firstIndex(of: "--ocr"),
   index + 1 < CommandLine.arguments.count {
    let path = CommandLine.arguments[index + 1]
    let url = URL(fileURLWithPath: path)
    guard FileManager.default.fileExists(atPath: url.path) else {
        print("no such file: \(path)")
        exit(1)
    }

    let semaphore = DispatchSemaphore(value: 0)
    var recognised: String?
    Task {
        recognised = await ScreenCapture.recogniseText(in: url)
        semaphore.signal()
    }
    semaphore.wait()

    if let recognised {
        print("recognised \(recognised.count) characters:")
        print("---")
        print(recognised)
        print("---")
    } else {
        print("no text recognised")
        exit(1)
    }
    exit(0)
}

// `--audio` is a feasibility spike for per-app volume. The Core Audio
// process-tap API is macOS 14.2+ and present in this SDK, but it is essentially
// untested on Intel hardware running Sequoia via OpenCore, so this answers
// "does it bind at all" before any mixer UI gets built on top of it.
if CommandLine.arguments.contains("--audio") {
    func systemProperty(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    func stringProperty(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = systemProperty(selector)
        var size = UInt32(MemoryLayout<CFString?>.size)
        var value: CFString?
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, pointer)
        }
        guard status == noErr, let value else { return nil }
        return value as String
    }

    var address = systemProperty(kAudioHardwarePropertyProcessObjectList)
    var size: UInt32 = 0
    let sizeStatus = AudioObjectGetPropertyDataSize(
        AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size
    )
    guard sizeStatus == noErr else {
        print("process list unavailable (OSStatus \(sizeStatus))")
        exit(1)
    }

    let count = Int(size) / MemoryLayout<AudioObjectID>.size
    var processes = [AudioObjectID](repeating: 0, count: count)
    let listStatus = AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &processes
    )
    guard listStatus == noErr else {
        print("process list read failed (OSStatus \(listStatus))")
        exit(1)
    }

    // Is the property even implemented here? A selector that is absent is a
    // different problem from one that reports false, and the fix differs.
    func supports(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        return AudioObjectHasProperty(object, &address)
    }

    if let sample = AudioProcessList.current(playingOnly: false).first {
        print("property support on \(sample.name):")
        print("  IsRunning:       \(supports(sample.id, kAudioProcessPropertyIsRunning))")
        print("  IsRunningOutput: \(supports(sample.id, kAudioProcessPropertyIsRunningOutput))")
        print("  IsRunningInput:  \(supports(sample.id, kAudioProcessPropertyIsRunningInput))")
        let running = AudioProcessList.integer(sample.id, kAudioProcessPropertyIsRunning) ?? 999
        let output = AudioProcessList.integer(sample.id, kAudioProcessPropertyIsRunningOutput) ?? 999
        print("  values: IsRunning=\(running) IsRunningOutput=\(output)  (999 = read failed)")
        print("")
    }

    // Does macOS actually report which processes are producing output?
    let tracked = AudioProcessList.current(playingOnly: false)
    let playing = tracked.filter(\.isPlaying)
    print("tracked processes: \(tracked.count), reporting playing: \(playing.count)")
    for process in playing { print("  playing: \(process.name)") }
    print("")

    print("audio processes: \(count)")
    var named: [(AudioObjectID, String)] = []
    for object in processes {
        let bundle = stringProperty(object, kAudioProcessPropertyBundleID) ?? "(unknown)"
        named.append((object, bundle))
        print("  \(object)  \(bundle)")
    }

    guard let target = named.first(where: { $0.1 != "(unknown)" }) else {
        print("\nno identifiable process to tap")
        exit(1)
    }

    print("\nattempting a tap on \(target.1)...")
    // The package targets macOS 14, but process taps arrived in 14.2.
    if #available(macOS 14.2, *) {
        let description = CATapDescription(stereoMixdownOfProcesses: [target.0])
        var tapID = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(description, &tapID)

        if tapStatus == noErr, tapID != kAudioObjectUnknown {
            print("\u{001B}[32mTAP CREATED\u{001B}[0m (id \(tapID)) — per-app audio is viable here")
            AudioHardwareDestroyProcessTap(tapID)
            print("tap destroyed cleanly")
        } else {
            let code = String(format: "%d (\'%@\')", tapStatus, fourCC(tapStatus))
            print("\u{001B}[31mTAP FAILED\u{001B}[0m — OSStatus \(code)")
            print("note: a CLI has no bundle, so this may be TCC rather than hardware")
        }
    } else {
        print("process taps need macOS 14.2 or newer")
    }
    exit(0)
}

func fourCC(_ value: OSStatus) -> String {
    let raw = UInt32(bitPattern: value)
    let bytes = [UInt8(truncatingIfNeeded: raw >> 24), UInt8(truncatingIfNeeded: raw >> 16),
                 UInt8(truncatingIfNeeded: raw >> 8), UInt8(truncatingIfNeeded: raw)]
    return bytes.allSatisfy { $0 >= 32 && $0 < 127 }
        ? String(decoding: bytes, as: UTF8.self) : "\(value)"
}

// `--disk` runs the cleaner's scan without the GUI, so its numbers can be
// checked against `du` directly.
if CommandLine.arguments.contains("--disk") {
    let formatter = ByteCountFormatter()
    formatter.countStyle = .file

    print("Scanning...\n")
    var grand: UInt64 = 0
    for category in Cleaner.performScan() {
        let preselected = category.items.filter(\.isSelected)
        grand += category.totalSize
        print("\u{001B}[1m\(category.title)\u{001B}[0m — \(formatter.string(fromByteCount: Int64(category.totalSize)))")
        print("  \(category.items.count) items, \(preselected.count) selected by default")
        for item in category.items.prefix(5) {
            let mark = item.isSelected ? "x" : " "
            print("  [\(mark)] \(formatter.string(fromByteCount: Int64(item.size)))\t\(item.name)")
        }
        if category.items.count > 5 { print("      ... \(category.items.count - 5) more") }
        print("")
    }
    print("Total reclaimable: \(formatter.string(fromByteCount: Int64(grand)))")
    exit(0)
}

if CommandLine.arguments.contains("--temp") {
    let smc = SMCConnection()
    guard (try? smc.open()) != nil else {
        print("0 0")
        exit(1)
    }
    let reader = SMCSensorReader(connection: smc)
    let temperature = reader.cpuTemperature() ?? 0
    let rpm = reader.fan(at: 0)?.actualRPM ?? 0
    print(String(format: "%.1f %.0f", temperature, rpm))
    smc.close()
    exit(0)
}

func heading(_ title: String) {
    print("\n\u{001B}[1m── \(title) ─────────────────────────────\u{001B}[0m")
}

func bytes(_ value: UInt64) -> String {
    let units = ["B", "KB", "MB", "GB", "TB"]
    var size = Double(value)
    var unit = 0
    while size >= 1024, unit < units.count - 1 { size /= 1024; unit += 1 }
    return String(format: "%.2f %@", size, units[unit])
}

// MARK: - SMC

heading("SMC")

let smc = SMCConnection()
do {
    try smc.open()
    let count = try smc.keyCount()
    print("connection      opened")
    print("keys advertised \(count)")

    let reader = SMCSensorReader(connection: smc)
    let discovered = try reader.discoverSensors()
    print("live temp keys  \(discovered.count)")

    heading("Temperatures")
    let temperatures = reader.temperatures().sorted { $0.value > $1.value }
    if temperatures.isEmpty {
        print("none reporting a plausible value")
    }
    for reading in temperatures {
        let key = reading.key.description.padding(toLength: 6, withPad: " ", startingAt: 0)
        let label = reading.label.padding(toLength: 24, withPad: " ", startingAt: 0)
        print(String(format: "%@ %@ %6.1f %@", key, label, reading.value, reading.unit.rawValue))
    }
    if let cpu = reader.cpuTemperature() {
        print(String(format: "\nCPU (chosen)   %.1f °C", cpu))
    }

    heading("Fans")
    let fans = reader.fans()
    print("fan count      \(reader.fanCount())")
    for fan in fans {
        print(String(format: "fan %d          %.0f RPM  (min %.0f, max %.0f, target %@)  load %.0f%%",
                     fan.index, fan.actualRPM, fan.minimumRPM, fan.maximumRPM,
                     fan.targetRPM.map { String(format: "%.0f", $0) } ?? "n/a",
                     fan.loadFraction * 100))
    }
    if fans.isEmpty { print("no fans reported") }

    if let power = reader.systemPower() {
        print(String(format: "\nsystem power   %.2f W", power))
    }
} catch {
    print("SMC unavailable: \(error)")
}

// MARK: - CPU

heading("CPU")

let cpu = CPUSampler()
_ = cpu.sample()               // establish the baseline
Thread.sleep(forTimeInterval: 1.0)
if let sample = cpu.sample() {
    print(String(format: "total          %.1f%% busy  (user %.1f%%, system %.1f%%, idle %.1f%%)",
                 sample.total.busy * 100, sample.total.user * 100,
                 sample.total.system * 100, sample.total.idle * 100))
    for (index, core) in sample.cores.enumerated() {
        print(String(format: "core %d         %.1f%%", index, core.busy * 100))
    }
} else {
    print("no sample")
}

// MARK: - Memory

heading("Memory")

if let memory = MemorySampler().sample() {
    print("total          \(bytes(memory.total))")
    print("used           \(bytes(memory.used))  (\(Int(memory.usedFraction * 100))%)")
    print("  active       \(bytes(memory.active))")
    print("  wired        \(bytes(memory.wired))")
    print("  compressed   \(bytes(memory.compressed))")
    print("free           \(bytes(memory.free))")
    print("swap           \(bytes(memory.swapUsed)) of \(bytes(memory.swapTotal))")
    print("pressure       \(memory.pressure.label)")
} else {
    print("no sample")
}

// MARK: - Battery

heading("Battery")

if let battery = BatterySampler().sample() {
    print(String(format: "charge         %.0f%%", battery.charge * 100))
    print("state          \(battery.isPluggedIn ? (battery.isCharging ? "charging" : "plugged in") : "on battery")")
    print(String(format: "health         %.1f%%  (%d of %d mAh) — %@",
                 battery.health * 100, battery.currentMaxCapacity,
                 battery.designCapacity, battery.healthVerdict))
    print("cycles         \(battery.cycleCount)")
    if let temperature = battery.temperature { print(String(format: "temperature    %.1f °C", temperature)) }
    if let volts = battery.voltage { print(String(format: "voltage        %.2f V", volts)) }
    if let amps = battery.amperage { print(String(format: "current        %.2f A", amps)) }
    if let watts = battery.watts { print(String(format: "power          %.2f W", watts)) }
    if let remaining = battery.timeRemaining {
        print(String(format: "remaining      %d:%02d", Int(remaining) / 3600, (Int(remaining) % 3600) / 60))
    }
} else {
    print("no battery data")
}

// MARK: - Disk

heading("Disk")

if let disk = DiskSampler().sample() {
    print("total          \(bytes(disk.total))")
    print("available      \(bytes(disk.available))\(disk.isLow ? "   ⚠ low" : "")")
    print("used           \(bytes(disk.used))  (\(Int(disk.usedFraction * 100))%)")
} else {
    print("no sample")
}

// MARK: - Network

heading("Network")

let network = NetworkSampler()
_ = network.sample()
Thread.sleep(forTimeInterval: 1.0)
if let sample = network.sample() {
    print("down           \(bytes(UInt64(sample.downloadBytesPerSecond)))/s")
    print("up             \(bytes(UInt64(sample.uploadBytesPerSecond)))/s")
    print("session total  ↓ \(bytes(sample.totalReceived))  ↑ \(bytes(sample.totalSent))")
} else {
    print("no sample")
}

smc.close()
print("")
