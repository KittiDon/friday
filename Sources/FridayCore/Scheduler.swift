import Foundation
import AppKit
import IOKit.ps

/// How often Friday is allowed to touch the hardware.
///
/// This is the whole energy policy in one place. On a dual-core 2015 laptop the
/// difference between polling every second and every fifteen is the difference
/// between an app worth running and one that costs you battery for nothing, so
/// nothing in Friday owns its own timer — everything goes through here.
public enum SamplingCadence: Sendable {
    /// The panel is open and the user is looking at the numbers.
    case foreground
    /// Menu bar readout only, on mains power.
    case background
    /// Menu bar readout only, on battery.
    case conserving
    /// Display asleep or the machine is idle. Nothing is sampled at all.
    case suspended

    public var interval: TimeInterval? {
        switch self {
        // Every second whenever the screen is on. Temperature and fan speed
        // are the numbers people watch move, and a five- or fifteen-second
        // readout is worse than useless — it shows a state that has passed.
        // The cost is kept down by *what* is sampled rather than how often:
        // with the panel closed only the CPU temperature, fan and load are
        // read, not all thirty-one sensors. See VitalsStore.refresh.
        case .foreground:  return 1.0
        case .background:  return 1.0
        case .conserving:  return 1.0
        case .suspended:   return nil
        }
    }

    public var label: String {
        switch self {
        case .foreground: return "Live — every second"
        case .background: return "Every second"
        case .conserving: return "Every second"
        case .suspended:  return "Paused"
        }
    }
}

/// Drives sampling at a cadence that follows what the machine is doing.
public final class Scheduler {
    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "com.kirtan.friday.sampler", qos: .utility)
    private let tick: () -> Void

    private var isPanelOpen = false
    private var isDisplayAsleep = false

    public private(set) var cadence: SamplingCadence = .background

    /// Called whenever the cadence changes, so the UI can say what it is doing.
    public var onCadenceChange: ((SamplingCadence) -> Void)?

    public init(tick: @escaping () -> Void) {
        self.tick = tick
        observePowerNotifications()
    }

    deinit {
        timer?.cancel()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    public func start() {
        reevaluate()
    }

    public func stop() {
        timer?.cancel()
        timer = nil
    }

    public func setPanelOpen(_ open: Bool) {
        guard isPanelOpen != open else { return }
        isPanelOpen = open
        // An opening panel should show fresh numbers immediately, not after a tick.
        if open { queue.async { [weak self] in self?.tick() } }
        reevaluate()
    }

    // MARK: Policy

    private func currentCadence() -> SamplingCadence {
        if isDisplayAsleep { return .suspended }
        if isPanelOpen { return .foreground }
        return PowerState.isOnBattery ? .conserving : .background
    }

    private func reevaluate() {
        let next = currentCadence()
        guard next.interval != cadence.interval || timer == nil else {
            cadence = next
            return
        }
        cadence = next
        onCadenceChange?(next)
        reschedule(next)
    }

    private func reschedule(_ cadence: SamplingCadence) {
        timer?.cancel()
        timer = nil

        guard let interval = cadence.interval else { return }

        let source = DispatchSource.makeTimerSource(queue: queue)
        // A generous leeway lets the kernel batch our wakeups with others,
        // which is most of the battery win on an older machine.
        source.schedule(deadline: .now(), repeating: interval, leeway: .milliseconds(500))
        source.setEventHandler { [weak self] in self?.tick() }
        source.resume()
        timer = source
    }

    // MARK: Power and display state

    private func observePowerNotifications() {
        let workspace = NSWorkspace.shared.notificationCenter

        workspace.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            self?.isDisplayAsleep = true
            self?.reevaluate()
        }

        workspace.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            self?.isDisplayAsleep = false
            self?.reevaluate()
        }

        // Plugging in or unplugging changes how much we are willing to spend.
        NotificationCenter.default.addObserver(
            forName: Notification.Name.NSProcessInfoPowerStateDidChange,
            object: nil, queue: .main
        ) { [weak self] _ in
            self?.reevaluate()
        }
    }
}

public enum PowerState {
    /// True when running on the battery rather than the adapter.
    ///
    /// Read from the power source's own state key. `IOPSGetProvidingPowerType`
    /// would be the obvious call, but it is not exposed in the Command Line
    /// Tools SDK this project builds against.
    public static var isOnBattery: Bool {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef]
        else { return false }

        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(snapshot, source)?
                .takeUnretainedValue() as? [String: Any],
                  let state = description[kIOPSPowerSourceStateKey] as? String
            else { continue }
            return state == kIOPSBatteryPowerValue
        }
        return false
    }

    /// Whether the user has asked macOS to trade performance for battery life.
    public static var isLowPowerMode: Bool {
        ProcessInfo.processInfo.isLowPowerModeEnabled
    }
}
