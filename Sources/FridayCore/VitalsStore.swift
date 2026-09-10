import Foundation
import Combine
import SMCKit
import FridayMetrics

/// Everything Friday knows about the machine at one instant.
public struct Vitals: Sendable {
    public var cpu: CPUSampler.Sample?
    public var memory: MemorySample?
    public var battery: BatterySample?
    public var disk: DiskSample?
    public var network: NetworkSample?
    public var temperatures: [SMCReading] = []
    public var fans: [SMCFan] = []
    public var cpuTemperature: Double?

    public init() {}
}

/// How worried we should be about heat.
///
/// The thresholds are set for a passively-cooled 2015 Air with a single fan,
/// where sustained work in the high eighties is normal but not something to
/// leave running unattended.
public enum ThermalStatus: Int, Comparable, Sendable {
    case cool = 0
    case warm = 1
    case hot = 2
    case critical = 3

    public static func < (lhs: ThermalStatus, rhs: ThermalStatus) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public init(temperature: Double) {
        switch temperature {
        case ..<65:  self = .cool
        case ..<80:  self = .warm
        case ..<92:  self = .hot
        default:     self = .critical
        }
    }

    public var label: String {
        switch self {
        case .cool: return "Cool"
        case .warm: return "Warm"
        case .hot: return "Hot"
        case .critical: return "Very hot"
        }
    }

    public var advice: String? {
        switch self {
        case .cool, .warm: return nil
        case .hot: return "Sustained load. Worth easing off if this holds."
        case .critical: return "Close something heavy — this is near the throttling point."
        }
    }
}

/// The single source of truth the UI observes.
@MainActor
public final class VitalsStore: ObservableObject {
    @Published public private(set) var vitals = Vitals()
    @Published public private(set) var cadence: SamplingCadence = .background
    @Published public private(set) var smcAvailable = false
    @Published public private(set) var smcError: String?

    /// Live state of the privileged fan helper, when it is installed.
    @Published public private(set) var fanControl: FanControlStatus?
    @Published public private(set) var fanHelperInstalled = false

    /// Whether macOS lets Friday move other apps' windows.
    @Published public private(set) var accessibilityTrusted = false

    /// Needed only so the switcher can show window titles rather than app names.
    @Published public private(set) var screenRecordingTrusted = false

    public private(set) var cpuHistory = History(capacity: 60)
    public private(set) var temperatureHistory = History(capacity: 60)
    public private(set) var memoryHistory = History(capacity: 60)

    private let cpuSampler = CPUSampler()
    private let memorySampler = MemorySampler()
    private let batterySampler = BatterySampler()
    private let diskSampler = DiskSampler()
    private let networkSampler = NetworkSampler()

    private let smc = SMCConnection()
    private var sensors: SMCSensorReader?
    private let fanClient = FanClient()
    private var scheduler: Scheduler?

    private let settings: FridaySettings
    private let alertMonitor: AlertMonitor

    /// Disk and battery health change slowly; sampling them every second is waste.
    private var slowTickCounter = 0
    private static let slowTickInterval = 10

    public init(settings: FridaySettings, alerts: AlertMonitor) {
        self.settings = settings
        self.alertMonitor = alerts
        connectSMC()
        let scheduler = Scheduler { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
        scheduler.onCadenceChange = { [weak self] cadence in
            Task { @MainActor in self?.cadence = cadence }
        }
        self.scheduler = scheduler
        // Prime the delta-based samplers so the first visible reading is real.
        _ = cpuSampler.sample()
        _ = networkSampler.sample()
        accessibilityTrusted = Accessibility.isTrusted
        screenRecordingTrusted = ScreenRecording.isTrusted
        refresh()
        scheduler.start()
    }

    deinit {
        smc.close()
    }

    public var thermalStatus: ThermalStatus {
        ThermalStatus(temperature: vitals.cpuTemperature ?? 0)
    }

    public func setPanelOpen(_ open: Bool) {
        scheduler?.setPanelOpen(open)
    }

    private func connectSMC() {
        do {
            try smc.open()
            let reader = SMCSensorReader(connection: smc)
            _ = try reader.discoverSensors()
            sensors = reader
            smcAvailable = true
        } catch {
            smcAvailable = false
            smcError = String(describing: error)
        }
    }

    // MARK: Window management

    /// Prompts for Accessibility, then re-checks shortly after — the user may
    /// grant it in System Settings while Friday keeps running.
    public func requestAccessibility() {
        Accessibility.request()
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            self?.accessibilityTrusted = Accessibility.isTrusted
        }
    }

    public func openAccessibilitySettings() {
        Accessibility.openSettings()
    }

    public func requestScreenRecording() {
        ScreenRecording.request()
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            self?.screenRecordingTrusted = ScreenRecording.isTrusted
        }
    }

    public func openScreenRecordingSettings() {
        ScreenRecording.openSettings()
    }

    // MARK: Fan control

    /// Asks the helper what the fan is doing.
    ///
    /// Socket I/O can block, so it never runs on the main actor even though the
    /// result is published there.
    private func refreshFanStatus() {
        let client = fanClient
        Task.detached(priority: .utility) { [weak self] in
            let installed = FanClient.isHelperInstalled
            let status = installed ? client.status() : nil
            guard let self else { return }
            await MainActor.run {
                self.fanHelperInstalled = installed
                self.fanControl = status
            }
        }
    }

    /// Raises the fan's minimum speed. The SMC stays free to go faster.
    public func setFanFloor(_ rpm: Double) {
        let client = fanClient
        Task.detached(priority: .userInitiated) { [weak self] in
            _ = client.setFloor(rpm)
            let status = client.status()
            guard let self else { return }
            await MainActor.run { self.fanControl = status }
        }
    }

    /// Hands the fan back to its stock curve.
    public func resetFanFloor() {
        let client = fanClient
        Task.detached(priority: .userInitiated) { [weak self] in
            _ = client.reset()
            let status = client.status()
            guard let self else { return }
            await MainActor.run { self.fanControl = status }
        }
    }

    private func refresh() {
        var next = vitals

        next.cpu = cpuSampler.sample()
        next.memory = memorySampler.sample()
        next.network = networkSampler.sample()

        if let sensors {
            next.temperatures = sensors.temperatures().sorted { $0.value > $1.value }
            next.fans = sensors.fans()
            next.cpuTemperature = sensors.cpuTemperature()
        }

        if slowTickCounter == 0 {
            next.battery = batterySampler.sample()
            next.disk = diskSampler.sample()
            refreshFanStatus()
            accessibilityTrusted = Accessibility.isTrusted
            screenRecordingTrusted = ScreenRecording.isTrusted
        }
        slowTickCounter = (slowTickCounter + 1) % Self.slowTickInterval

        if let busy = next.cpu?.total.busy { cpuHistory.append(busy) }
        if let temperature = next.cpuTemperature { temperatureHistory.append(temperature) }
        if let used = next.memory?.usedFraction { memoryHistory.append(used) }

        vitals = next
        alertMonitor.evaluate(vitals: next, settings: settings)
    }
}
