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
    /// Installed, but built before this version of Friday.
    @Published public private(set) var fanHelperOutdated = false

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
            let outdated = installed ? client.isOutdated() : false
            guard let self else { return }
            await MainActor.run {
                self.fanHelperInstalled = installed
                self.fanHelperOutdated = outdated
                self.fanControl = status
            }
        }
    }

    /// Switches the fan between the Mac's own curve and full speed.
    public func setFanMode(_ mode: FanMode) {
        let client = fanClient
        Task.detached(priority: .userInitiated) { [weak self] in
            _ = client.setMode(mode)
            let status = client.status()
            guard let self else { return }
            await MainActor.run { self.fanControl = status }
        }
    }

    /// Current mode, or `.auto` when the helper is not installed.
    public var fanMode: FanMode { fanControl?.mode ?? .auto }

    /// Samples once a second. What it reads depends on whether anyone is
    /// looking: with the panel closed only the few values the menu bar shows
    /// are read, which is three SMC calls rather than sixty-odd.
    private func refresh() {
        let isPanelOpen = scheduler?.cadence == .foreground
        var next = vitals

        next.cpu = cpuSampler.sample()

        if let sensors {
            // Always cheap: the readout needs these every tick.
            next.cpuTemperature = sensors.cpuTemperature()
            next.fans = sensors.fans()

            // The full sensor sweep is only worth it when it is on screen.
            if isPanelOpen {
                next.temperatures = sensors.temperatures().sorted { $0.value > $1.value }
            }
        }

        if isPanelOpen {
            next.memory = memorySampler.sample()
            next.network = networkSampler.sample()
        }

        // A held fan mode lives only as long as the helper connection, so it is
        // refreshed every tick rather than every tenth. That doubles as the
        // keepalive; letting it lapse would silently drop back to auto.
        if fanControl?.mode != .auto && fanHelperInstalled {
            refreshFanStatus()
        }

        if slowTickCounter == 0 {
            next.battery = batterySampler.sample()
            next.disk = diskSampler.sample()
            // Alerts watch memory pressure, so it is sampled on the slow tick
            // even when the panel is closed and the full sweep is skipped.
            if !isPanelOpen { next.memory = memorySampler.sample() }
            refreshFanStatus()
        }
        slowTickCounter = (slowTickCounter + 1) % Self.slowTickInterval

        if let busy = next.cpu?.total.busy { cpuHistory.append(busy) }
        if let temperature = next.cpuTemperature { temperatureHistory.append(temperature) }
        if isPanelOpen, let used = next.memory?.usedFraction { memoryHistory.append(used) }

        vitals = next
        alertMonitor.evaluate(vitals: next, settings: settings)
    }
}
