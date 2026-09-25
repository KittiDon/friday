import Foundation
import Darwin
import SMCKit

// Friday's fan helper.
//
// Writing SMC keys requires root, so this runs as a LaunchDaemon while the main
// app stays unprivileged. It is deliberately small and does exactly one thing:
// set a fan's minimum RPM, within the range the hardware reports — either to a
// fixed mode a client asks for, or following CPU temperature (the curve).
//
// Safety rules, in order of importance:
//   1. The curve only ever writes `F0Mn`. Manual override (`FS!`) can pin a
//      fan low, so nothing that changes speed with temperature may use it.
//   2. Requested values are clamped to the SMC's own min/max.
//   3. Max is released when no client has been heard from for 15 minutes, or
//      the helper is asked to stop, so a crashed Friday cannot leave the fan
//      pinned. The curve regulates itself and needs no client.
//   4. Commands are a fixed vocabulary. Nothing here executes arbitrary input.

// A dry run serves the real protocol against real SMC *reads*, but never
// writes and never needs root. It exists so the client conversation can be
// verified before the privileged install, rather than after.
let isDryRun = CommandLine.arguments.contains("--dry-run")
let socketPath: String = {
    if let index = CommandLine.arguments.firstIndex(of: "--socket"),
       index + 1 < CommandLine.arguments.count {
        return CommandLine.arguments[index + 1]
    }
    return "/var/run/com.kirtan.friday.fan.sock"
}()
let statePath = "/var/db/com.kirtan.friday.fan-stock"
let modePath = "/var/db/com.kirtan.friday.fan-mode"
// Short, because the helper serves one client at a time: a connection that
// goes quiet must not block every other client for minutes. Clients send a
// command and disconnect, so this only ever bites a stalled one.
// Long enough that a panel sitting idle does not lose its mode, short enough
// that a crashed app still hands the fan back promptly. The app pings well
// inside this while a non-auto mode is active.
let clientTimeoutSeconds: time_t = 90

func log(_ message: String) {
    FileHandle.standardError.write(Data("friday-fan: \(message)\n".utf8))
}

guard isDryRun || geteuid() == 0 else {
    log("must run as root")
    exit(1)
}

// Writing a reply to a client that has already hung up raises SIGPIPE, whose
// default action is to kill the process. A socket daemon must never take that
// default: without this the helper dies on every client that disconnects
// mid-exchange, and launchd quietly restarts it in a loop.
signal(SIGPIPE, SIG_IGN)

// MARK: - Stock value persistence
//
// F0Mn survives until the machine reboots, so after an unclean exit the current
// value may be one Friday set rather than the factory default. The real stock
// value is recorded on first run of each boot and reused for the rest of it.

func bootTimeStamp() -> String {
    var boot = timeval()
    var size = MemoryLayout<timeval>.size
    var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
    guard sysctl(&mib, 2, &boot, &size, nil, 0) == 0 else { return "unknown" }
    return "\(boot.tv_sec)"
}

func loadRecordedStock() -> Double? {
    guard let text = try? String(contentsOfFile: statePath, encoding: .utf8) else { return nil }
    let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ")
    guard parts.count == 2, parts[0] == bootTimeStamp(), let value = Double(parts[1]) else {
        return nil
    }
    return value
}

func recordStock(_ value: Double) {
    guard !isDryRun else { return }
    try? "\(bootTimeStamp()) \(value)".write(toFile: statePath, atomically: true, encoding: .utf8)
}

// MARK: - Hardware

let smc = SMCConnection()
do {
    try smc.open()
} catch {
    log("cannot open SMC: \(error)")
    exit(1)
}

guard let fan = SMCFanController(connection: smc, index: 0, stockMinimum: loadRecordedStock()) else {
    log("no controllable fan found")
    exit(1)
}
recordStock(fan.stockMinimum)
log("ready — fan floor \(Int(fan.stockMinimum)) RPM, ceiling \(Int(fan.maximum)) RPM")

let sensors = SMCSensorReader(connection: smc)

// Every SMC conversation — commands, the watchdog, the curve, shutdown — runs
// on this one queue. A write and its read-back must not interleave with
// another thread's.
let fanQueue = DispatchQueue(label: "com.kirtan.friday.fan")

// In a dry run the floor is only simulated, so the client round-trip — set a
// mode, read it back — can be verified without writing to hardware.
var simulatedMode: FanMode = .auto

/// What this process last applied. Tracked in memory so a disconnect does not
/// need an SMC read to decide whether anything must be undone — three
/// processes on this Mac talk to the SMC, and the fewer calls the better.
var appliedMode: FanMode = .auto

var activeMode: FanMode { isDryRun ? simulatedMode : appliedMode }

/// What to go back to when Max times out, and what to start in after a
/// restart: auto or curve. Max is never remembered — it is a boost, not a
/// setting.
var baseMode: FanMode = {
    guard !isDryRun,
          let text = try? String(contentsOfFile: modePath, encoding: .utf8),
          let mode = FanMode(rawValue: text.trimmingCharacters(in: .whitespacesAndNewlines)),
          mode != .max else { return .auto }
    return mode
}()

func rememberBase(_ mode: FanMode) {
    baseMode = mode
    guard !isDryRun else { return }
    try? mode.rawValue.write(toFile: modePath, atomically: true, encoding: .utf8)
}

func releaseFloor(_ reason: String) {
    if isDryRun {
        simulatedMode = .auto
        return
    }
    guard appliedMode != .auto else { return }
    do {
        try fan.restoreStock()
        appliedMode = .auto
        log("returned to auto (\(reason))")
    } catch {
        log("FAILED to return to auto: \(error)")
    }
}

// MARK: - Curve
//
// Apple's own curve lets this Air's die sit in the high 90s before the fan gets
// going, and the chip cuts its clocks near 100 °C. The curve raises the floor
// early instead: factory minimum below `curveStart`, full speed from
// `curveFull`, a straight line between. The Mac can still go faster than the
// floor whenever it wants.

/// Die temperature swings ten degrees within a second under bursty load, and a
/// fan that follows it raw hunts audibly. So readings are smoothed first.
var smoothedTemperature: Double?
/// What the curve last applied, so a tick only writes when that changes.
var curveFloor: Double?
var unreadableTicks = 0
var curveWriteFailing = false

func resetCurve() {
    smoothedTemperature = nil
    curveFloor = nil
    unreadableTicks = 0
    curveWriteFailing = false
}

func curveTarget(for temperature: Double) -> Double {
    let span = FanHelperProtocol.curveFull - FanHelperProtocol.curveStart
    let fraction = min(max((temperature - FanHelperProtocol.curveStart) / span, 0), 1)
    let rpm = fan.stockMinimum + (fan.maximum - fan.stockMinimum) * fraction
    return (rpm / 100).rounded() * 100
}

func curveTick() {
    guard activeMode == .curve else { return }

    guard let reading = sensors.cpuTemperature() else {
        unreadableTicks += 1
        // Blind is no reason to guess. Hand the fan to the Mac's own curve
        // until the sensor answers again.
        if unreadableTicks == 3 {
            if !isDryRun { fan.setFloor(fan.stockMinimum) }
            curveFloor = fan.stockMinimum
            log("curve: CPU temperature unreadable, fan back on the Mac's own curve")
        }
        return
    }
    unreadableTicks = 0

    let smoothed = smoothedTemperature.map { $0 + (reading - $0) * 0.4 } ?? reading
    smoothedTemperature = smoothed

    var target = curveTarget(for: smoothed)
    // Rise at once, fall gently: a fan that drops and surges every few seconds
    // is more noticeable than one that is briefly a little fast.
    if let previous = curveFloor, target < previous {
        target = max(target, previous - 300)
    }
    guard target != curveFloor else { return }

    if isDryRun || fan.setFloor(target) {
        curveFloor = target
        if curveWriteFailing { log("curve: fan minimum accepted again") }
        curveWriteFailing = false
    } else if !curveWriteFailing {
        curveWriteFailing = true
        log("curve: the SMC ignored a fan minimum of \(Int(target)) RPM")
    }
}

// MARK: - Shutdown

func shutdown(_ reason: String) -> Never {
    releaseFloor(reason)
    unlink(socketPath)
    smc.close()
    exit(0)
}

for signalNumber in [SIGTERM, SIGINT, SIGHUP] {
    signal(signalNumber, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: fanQueue)
    source.setEventHandler { shutdown("signal \(signalNumber)") }
    source.resume()
    // Held for the process lifetime.
    _ = Unmanaged.passRetained(source as AnyObject)
}

// MARK: - Socket

// sockaddr_un.sun_path is 104 bytes on macOS. strlcpy would truncate a longer
// path without complaint, and the mismatch is baffling to debug: unlink removes
// the full path while bind uses the truncated one, so a stale socket survives
// and bind fails with "address already in use".
let sunPathCapacity = MemoryLayout.size(ofValue: sockaddr_un().sun_path)
if socketPath.utf8.count >= sunPathCapacity {
    log("socket path is \(socketPath.utf8.count) bytes, limit is \(sunPathCapacity - 1)")
    exit(1)
}

unlink(socketPath)

let listener = socket(AF_UNIX, SOCK_STREAM, 0)
guard listener >= 0 else {
    log("socket() failed")
    exit(1)
}

var address = sockaddr_un()
address.sun_family = sa_family_t(AF_UNIX)
// Read the capacity before sun_path is exclusively borrowed below.
let pathCapacity = MemoryLayout.size(ofValue: address.sun_path)
withUnsafeMutablePointer(to: &address.sun_path) { pointer in
    pointer.withMemoryRebound(to: CChar.self, capacity: pathCapacity) { path in
        _ = strlcpy(path, socketPath, pathCapacity)
    }
}

let bound = withUnsafePointer(to: &address) { pointer in
    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
        bind(listener, generic, socklen_t(MemoryLayout<sockaddr_un>.size))
    }
}
guard bound == 0 else {
    log("bind() failed: \(String(cString: strerror(errno)))")
    exit(1)
}

// Root owns it; the admin group may talk to it. Not world-writable.
chmod(socketPath, 0o660)
var adminGroup = Darwin.group()
var groupBuffer = [CChar](repeating: 0, count: 4096)
var groupResult: UnsafeMutablePointer<Darwin.group>?
if !isDryRun,
   getgrnam_r("admin", &adminGroup, &groupBuffer, groupBuffer.count, &groupResult) == 0,
   groupResult != nil {
    chown(socketPath, 0, adminGroup.gr_gid)
}

// A backlog of one means a second client is refused rather than queued.
guard listen(listener, 8) == 0 else {
    log("listen() failed")
    exit(1)
}

// MARK: - Command loop

/// The complete command vocabulary. Anything else is rejected.
func handle(_ line: String) -> String {
    let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
    guard let command = parts.first?.uppercased() else { return "ERR empty" }

    switch command {
    case "PING":
        return "OK pong"

    case "VERSION":
        return "OK version=\(FanHelperProtocol.version)"

    case "STATUS":
        guard let status = fan.status() else { return "ERR no status" }
        // The floor alone cannot tell a curve from auto, so trust what was applied.
        let mode = appliedMode == .curve || isDryRun ? activeMode : status.mode
        let floor: Double
        if isDryRun {
            switch simulatedMode {
            case .auto: floor = status.stockMinimum
            case .curve: floor = curveFloor ?? status.stockMinimum
            case .max: floor = status.maximum
            }
        } else {
            floor = status.currentFloor
        }
        // Outside curve mode nothing updates the smoothed value, so it goes stale.
        let temperature = (activeMode == .curve ? smoothedTemperature : nil)
            ?? sensors.cpuTemperature() ?? 0
        return String(
            format: "OK actual=%.0f floor=%.0f stock=%.0f max=%.0f temp=%.1f mode=%@",
            status.actualRPM, floor, status.stockMinimum,
            status.maximum, temperature, mode.rawValue
        )

    case "MODE":
        guard parts.count == 2, let mode = FanMode(rawValue: parts[1].lowercased()) else {
            return "ERR usage: MODE auto|curve|max"
        }
        if mode == .curve {
            guard sensors.cpuTemperature() != nil else {
                return "ERR no CPU temperature sensor to follow"
            }
            resetCurve()
            if isDryRun { simulatedMode = .curve } else { appliedMode = .curve }
            curveTick()
            guard curveFloor != nil else {
                releaseFloor("the SMC ignored the curve's fan minimum")
                return "ERR the SMC ignored the fan minimum"
            }
            rememberBase(.curve)
            log(String(format: "mode set to curve (%.0f–%.0f °C)",
                       FanHelperProtocol.curveStart, FanHelperProtocol.curveFull))
            return "OK mode=curve"
        }
        if isDryRun {
            simulatedMode = mode
            if mode == .auto { rememberBase(.auto) }
            log("dry run: would set mode \(mode.rawValue)")
            return "OK mode=\(mode.rawValue)"
        }
        do {
            let took = try fan.setMode(mode)
            guard took else {
                log("no mechanism worked for \(mode.rawValue); the SMC ignored every write")
                return "ERR no fan mechanism on this Mac accepted the write"
            }
            appliedMode = mode
            if mode == .auto { rememberBase(.auto) }
            log("mode set to \(mode.rawValue) via \(fan.lastMechanism.rawValue)")
            return "OK mode=\(mode.rawValue) via=\(fan.lastMechanism.rawValue)"
        } catch {
            return "ERR \(error)"
        }

    case "DIAG":
        // Reports which mechanisms this Mac honours, so a failure needs no
        // second round trip to diagnose.
        let findings = fan.probeMechanisms()
        for line in findings { log("diag: \(line)") }
        return "OK " + findings.joined(separator: " | ")

    case "RESET":
        do {
            try fan.restoreStock()
            appliedMode = .auto
            rememberBase(.auto)
            log("mode reset to auto")
            return "OK mode=auto"
        } catch {
            return "ERR \(error)"
        }

    default:
        return "ERR unknown command"
    }
}

// Drop out of Max if nothing has been heard for a while, so a crashed or quit
// Friday cannot leave the fan pinned indefinitely. The curve is exempt: it
// follows temperature by itself and is never "pinned".
let idleRevertSeconds: TimeInterval = 15 * 60
var lastCommandAt = Date()

let watchdog = DispatchSource.makeTimerSource(queue: fanQueue)
watchdog.schedule(deadline: .now() + 60, repeating: 60, leeway: .seconds(10))
watchdog.setEventHandler {
    guard appliedMode == .max,
          Date().timeIntervalSince(lastCommandAt) > idleRevertSeconds else { return }
    let reason = "no contact for \(Int(idleRevertSeconds / 60)) minutes"
    if baseMode == .curve {
        resetCurve()
        appliedMode = .curve
        curveTick()
        log("max released back to curve (\(reason))")
    } else {
        releaseFloor(reason)
    }
}
watchdog.resume()

// Two seconds is quick enough to catch a load spike before the die gets to
// the throttle point, and cheap: one SMC read, and a write only on change.
let curveTimer = DispatchSource.makeTimerSource(queue: fanQueue)
curveTimer.schedule(deadline: .now() + 2, repeating: 2, leeway: .milliseconds(500))
curveTimer.setEventHandler(handler: curveTick)
curveTimer.resume()

if baseMode == .curve {
    fanQueue.sync {
        appliedMode = .curve
        curveTick()
    }
    log("resumed curve from the last session")
}

log("listening on \(socketPath)")

while true {
    let client = accept(listener, nil, nil)
    if client < 0 { continue }

    // A client that stops talking must not hold the fan floor indefinitely.
    var timeout = timeval(tv_sec: clientTimeoutSeconds, tv_usec: 0)
    setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

    // The process ignores SIGPIPE already, but asking the kernel not to raise
    // it for this socket means a write to a hung-up client fails locally with
    // EPIPE rather than depending on signal disposition. A root daemon dying
    // mid-reply is exactly the failure this had, and it restarts silently.
    var noSignal: Int32 = 1
    setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))

    var buffer = [UInt8](repeating: 0, count: 512)
    var pending = ""

    readLoop: while true {
        let count = read(client, &buffer, buffer.count)
        guard count > 0 else { break readLoop }

        pending += String(decoding: buffer[0..<count], as: UTF8.self)
        while let newline = pending.firstIndex(of: "\n") {
            let line = String(pending[pending.startIndex..<newline])
                .trimmingCharacters(in: .whitespaces)
            pending = String(pending[pending.index(after: newline)...])

            guard !line.isEmpty else { continue }
            var response = fanQueue.sync {
                lastCommandAt = Date()
                return handle(line)
            } + "\n"
            let written = response.withUTF8 { bytes in
                write(client, bytes.baseAddress, bytes.count)
            }
            if written <= 0 {
                // EPIPE now surfaces here rather than as a fatal signal.
                log("client went away mid-reply")
                break readLoop
            }
        }
    }

    close(client)
    // Deliberately NOT released here. Tying the floor to a live connection made
    // the daemon fragile — a half-open socket wedged the whole accept loop —
    // and it buys little: max is the safe direction, so a floor that lingers is
    // loud, never dangerous. The watchdog below reverts it instead.
}
