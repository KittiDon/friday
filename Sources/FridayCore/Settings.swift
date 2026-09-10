import Foundation
import ServiceManagement
import Combine

/// What Friday shows in the menu bar itself.
public struct MenuBarReadout: OptionSet, Sendable, Codable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let cpu         = MenuBarReadout(rawValue: 1 << 0)
    public static let temperature = MenuBarReadout(rawValue: 1 << 1)
    public static let memory      = MenuBarReadout(rawValue: 1 << 2)
    public static let fan         = MenuBarReadout(rawValue: 1 << 3)
    public static let battery     = MenuBarReadout(rawValue: 1 << 4)

    /// Temperature alone. The bar should say one thing well.
    public static let `default`: MenuBarReadout = [.temperature]

    public static let all: [(item: MenuBarReadout, label: String)] = [
        (.cpu, "CPU"),
        (.temperature, "Temp"),
        (.memory, "Memory"),
        (.fan, "Fan"),
        (.battery, "Battery")
    ]
}

/// Friday's preferences.
///
/// Deliberately small and stored in UserDefaults. Everything here is a display
/// or threshold choice; nothing that would be painful to lose.
@MainActor
public final class FridaySettings: ObservableObject {
    private let defaults = UserDefaults.standard

    @Published public var readout: MenuBarReadout {
        didSet { defaults.set(readout.rawValue, forKey: Key.readout) }
    }

    @Published public var alertsEnabled: Bool {
        didSet { defaults.set(alertsEnabled, forKey: Key.alertsEnabled) }
    }

    /// Sustained CPU temperature that counts as a problem, in °C.
    @Published public var temperatureThreshold: Double {
        didSet { defaults.set(temperatureThreshold, forKey: Key.temperatureThreshold) }
    }

    /// Free space below which the disk counts as low, in GB.
    @Published public var lowDiskThreshold: Double {
        didSet { defaults.set(lowDiskThreshold, forKey: Key.lowDiskThreshold) }
    }

    @Published public var runawayDetectionEnabled: Bool {
        didSet { defaults.set(runawayDetectionEnabled, forKey: Key.runawayDetection) }
    }

    private enum Key {
        static let readout = "menuBarReadout"
        static let alertsEnabled = "alertsEnabled"
        static let temperatureThreshold = "temperatureThreshold"
        static let lowDiskThreshold = "lowDiskThreshold"
        static let runawayDetection = "runawayDetection"
    }

    public init() {
        let storedReadout = defaults.object(forKey: Key.readout) as? Int
        readout = storedReadout.map(MenuBarReadout.init(rawValue:)) ?? .default
        alertsEnabled = defaults.object(forKey: Key.alertsEnabled) as? Bool ?? true
        // Chosen for a passively-cooled Air: sustained work in the high eighties
        // is normal here, so the bar sits above that rather than at a textbook 80.
        temperatureThreshold = defaults.object(forKey: Key.temperatureThreshold) as? Double ?? 95
        lowDiskThreshold = defaults.object(forKey: Key.lowDiskThreshold) as? Double ?? 10
        runawayDetectionEnabled = defaults.object(forKey: Key.runawayDetection) as? Bool ?? true
    }
}

/// Start Friday when you log in.
public enum LaunchAtLogin {
    public static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    /// Returns the resulting state, which may differ from what was asked if
    /// macOS refused — an unregistered bundle cannot always register itself.
    @discardableResult
    public static func set(_ enabled: Bool) -> Bool {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            return isEnabled
        }
        return isEnabled
    }

    /// Whether macOS is willing to talk about this at all. A bundle that was
    /// never launched from a stable location may report `.notFound`.
    public static var isAvailable: Bool {
        SMAppService.mainApp.status != .notFound
    }
}
