import Foundation
import Combine
import FridayMetrics

public struct FridayAlert: Identifiable, Sendable, Equatable {
    public enum Severity: Int, Sendable, Comparable {
        case notice = 0, warning = 1, serious = 2
        public static func < (lhs: Severity, rhs: Severity) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public let id: String
    public let title: String
    public let detail: String
    public let severity: Severity
    public let symbol: String
}

/// A process holding the CPU for long enough to be a problem rather than a task.
public struct RunawayProcess: Identifiable, Sendable, Equatable {
    public let id: Int32
    public let name: String
    public let cpu: Double
    public let elapsed: String
    public let sustainedFor: Int   // consecutive samples
}

/// Watches for the handful of conditions worth interrupting someone about.
///
/// The runaway detector exists because of a real incident on this machine: a
/// stuck `corespeechd` held 57% of the CPU for twenty-nine hours, sat the Mac
/// at 98–104 °C, and gave no indication anywhere in the system that it was
/// happening. A daemon with an enormous uptime *and* sustained CPU is the exact
/// signature, and nothing in macOS surfaces it.
@MainActor
public final class AlertMonitor: ObservableObject {
    @Published public private(set) var alerts: [FridayAlert] = []
    @Published public private(set) var runaways: [RunawayProcess] = []

    /// pid -> how many consecutive samples it has been busy for.
    private var sustained: [Int32: Int] = [:]
    private var lastProcessScan = Date.distantPast

    /// A process must hold this much CPU to count towards a streak.
    private static let cpuThreshold = 35.0
    /// Streak length before it is called a runaway. At one scan a minute, five
    /// minutes — long enough that compiles and video exports do not trip it.
    private static let sustainedSamples = 5
    private static let scanInterval: TimeInterval = 60

    public init() {}

    public var highestSeverity: FridayAlert.Severity? {
        alerts.map(\.severity).max()
    }

    public func evaluate(vitals: Vitals, settings: FridaySettings) {
        guard settings.alertsEnabled else {
            alerts = []
            runaways = []
            return
        }

        var found: [FridayAlert] = []

        if let temperature = vitals.cpuTemperature, temperature >= settings.temperatureThreshold {
            found.append(FridayAlert(
                id: "thermal",
                title: String(format: "CPU at %.0f °C", temperature),
                detail: "Close to the throttling point. Something heavy is running.",
                severity: temperature >= settings.temperatureThreshold + 5 ? .serious : .warning,
                symbol: "thermometer.high"
            ))
        }

        if let memory = vitals.memory, memory.pressure != .normal {
            found.append(FridayAlert(
                id: "memory",
                title: "Memory pressure \(memory.pressure.label.lowercased())",
                detail: "The Mac is compressing and swapping to keep up.",
                severity: memory.pressure == .critical ? .serious : .warning,
                symbol: "memorychip"
            ))
        }

        if let disk = vitals.disk {
            let freeGB = Double(disk.available) / 1_000_000_000
            if freeGB < settings.lowDiskThreshold {
                found.append(FridayAlert(
                    id: "disk",
                    title: String(format: "%.1f GB free", freeGB),
                    detail: "macOS misbehaves well before the disk is actually full.",
                    severity: freeGB < 5 ? .serious : .warning,
                    symbol: "internaldrive"
                ))
            }
        }

        if let battery = vitals.battery, !battery.isPluggedIn, battery.charge < 0.15 {
            found.append(FridayAlert(
                id: "battery",
                title: String(format: "Battery at %.0f%%", battery.charge * 100),
                detail: battery.timeRemaining.map {
                    "About \(Int($0 / 60)) minutes left."
                } ?? "Running low.",
                severity: battery.charge < 0.08 ? .serious : .warning,
                symbol: "battery.25"
            ))
        }

        if settings.runawayDetectionEnabled {
            scanForRunaways()
            for runaway in runaways {
                found.append(FridayAlert(
                    id: "runaway-\(runaway.id)",
                    title: "\(runaway.name) is stuck",
                    detail: String(
                        format: "%.0f%% CPU for %d minutes, running %@. Restarting it may help.",
                        runaway.cpu, runaway.sustainedFor, runaway.elapsed
                    ),
                    severity: .serious,
                    symbol: "exclamationmark.arrow.circlepath"
                ))
            }
        }

        alerts = found.sorted { $0.severity > $1.severity }
    }

    // MARK: Runaway detection

    private func scanForRunaways() {
        guard Date().timeIntervalSince(lastProcessScan) >= Self.scanInterval else { return }
        lastProcessScan = Date()

        let samples = Self.topProcesses()
        var stillBusy: Set<Int32> = []

        for sample in samples where sample.cpu >= Self.cpuThreshold {
            stillBusy.insert(sample.pid)
            sustained[sample.pid, default: 0] += 1
        }

        // A process that calmed down loses its streak entirely; this is about
        // sustained load, not a total.
        for pid in sustained.keys where !stillBusy.contains(pid) {
            sustained.removeValue(forKey: pid)
        }

        runaways = samples.compactMap { sample in
            guard let streak = sustained[sample.pid], streak >= Self.sustainedSamples else { return nil }
            return RunawayProcess(
                id: sample.pid,
                name: sample.name,
                cpu: sample.cpu,
                elapsed: sample.elapsed,
                sustainedFor: streak
            )
        }
    }

    public struct ProcessSample: Sendable {
        public let pid: Int32
        public let cpu: Double
        public let elapsed: String
        public let name: String
    }

    /// Reads the busiest processes. `ps` once a minute is far cheaper than
    /// holding a sampling API open.
    public nonisolated static func topProcesses() -> [ProcessSample] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-Ao", "pid,pcpu,etime,comm", "-r"]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        guard (try? process.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let text = String(decoding: data, as: UTF8.self)
        var results: [ProcessSample] = []

        for line in text.split(separator: "\n").dropFirst().prefix(8) {
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            guard fields.count >= 4,
                  let pid = Int32(fields[0]),
                  let cpu = Double(fields[1]) else { continue }

            let path = fields[3...].joined(separator: " ")
            let name = (path as NSString).lastPathComponent
            // Never flag ourselves, or the ps we just spawned.
            guard pid != ProcessInfo.processInfo.processIdentifier, name != "ps" else { continue }

            results.append(ProcessSample(
                pid: pid,
                cpu: cpu,
                elapsed: String(fields[2]),
                name: name
            ))
        }
        return results
    }
}
