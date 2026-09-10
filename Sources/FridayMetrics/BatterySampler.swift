import Foundation
import IOKit
import IOKit.ps

public struct BatterySample: Sendable {
    public let charge: Double            // 0...1
    public let isCharging: Bool
    public let isPluggedIn: Bool
    public let cycleCount: Int
    public let designCapacity: Int       // mAh
    public let currentMaxCapacity: Int   // mAh
    public let temperature: Double?      // °C
    public let voltage: Double?          // V
    public let amperage: Double?         // A, negative while discharging
    public let timeRemaining: TimeInterval?

    public init(
        charge: Double, isCharging: Bool, isPluggedIn: Bool, cycleCount: Int,
        designCapacity: Int, currentMaxCapacity: Int, temperature: Double?,
        voltage: Double?, amperage: Double?, timeRemaining: TimeInterval?
    ) {
        self.charge = charge
        self.isCharging = isCharging
        self.isPluggedIn = isPluggedIn
        self.cycleCount = cycleCount
        self.designCapacity = designCapacity
        self.currentMaxCapacity = currentMaxCapacity
        self.temperature = temperature
        self.voltage = voltage
        self.amperage = amperage
        self.timeRemaining = timeRemaining
    }

    /// Capacity the battery can still hold, against what it shipped with.
    public var health: Double {
        guard designCapacity > 0 else { return 0 }
        return min(Double(currentMaxCapacity) / Double(designCapacity), 1)
    }

    /// Instantaneous power flow in watts. Negative means draining.
    public var watts: Double? {
        guard let voltage, let amperage else { return nil }
        return voltage * amperage
    }

    /// A rough verdict on whether the battery is worth replacing.
    public var healthVerdict: String {
        switch (health, cycleCount) {
        case let (h, c) where h >= 0.85 && c < 800: return "Good"
        case let (h, _) where h >= 0.75: return "Fair"
        case let (h, _) where h >= 0.60: return "Worn"
        default: return "Service recommended"
        }
    }
}

/// Reads battery state from IOKit.
///
/// Everything here is unprivileged: cycle count, true capacity and live wattage
/// all come straight from the battery's own controller.
public final class BatterySampler {
    public init() {}

    public func sample() -> BatterySample? {
        let service = IOServiceGetMatchingService(
            kIOMainPortDefault,
            IOServiceMatching("AppleSmartBattery")
        )
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        var unmanaged: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &unmanaged, kCFAllocatorDefault, 0) == kIOReturnSuccess,
              let properties = unmanaged?.takeRetainedValue() as? [String: Any] else {
            return nil
        }

        let designCapacity = properties["DesignCapacity"] as? Int ?? 0
        let maxCapacity = properties["AppleRawMaxCapacity"] as? Int
            ?? properties["MaxCapacity"] as? Int ?? 0
        let currentCapacity = properties["AppleRawCurrentCapacity"] as? Int
            ?? properties["CurrentCapacity"] as? Int ?? 0

        // Prefer the figure macOS itself displays. The raw capacity ratio is a
        // few points off what the menu bar shows, and disagreeing with the
        // system about something this visible just reads as a bug.
        let charge: Double = Self.displayedCharge()
            ?? (maxCapacity > 0 ? min(Double(currentCapacity) / Double(maxCapacity), 1) : 0)

        // The registry reports amperage as an unsigned value that has wrapped;
        // reinterpreting the bit pattern recovers the negative discharge figure.
        var amperage: Double?
        if let raw = properties["Amperage"] as? Int {
            amperage = Double(raw) / 1000.0
        } else if let raw = properties["Amperage"] as? UInt64 {
            amperage = Double(Int64(bitPattern: raw)) / 1000.0
        }

        let voltage = (properties["Voltage"] as? Int).map { Double($0) / 1000.0 }
        // Battery temperature arrives in hundredths of a degree.
        let temperature = (properties["Temperature"] as? Int).map { Double($0) / 100.0 }

        return BatterySample(
            charge: charge,
            isCharging: properties["IsCharging"] as? Bool ?? false,
            isPluggedIn: properties["ExternalConnected"] as? Bool ?? false,
            cycleCount: properties["CycleCount"] as? Int ?? 0,
            designCapacity: designCapacity,
            currentMaxCapacity: maxCapacity,
            temperature: temperature,
            voltage: voltage,
            amperage: amperage,
            timeRemaining: Self.timeRemaining()
        )
    }

    /// The percentage macOS shows in the menu bar, via the power-sources API.
    static func displayedCharge() -> Double? {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }

        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(snapshot, source)?
                .takeUnretainedValue() as? [String: Any],
                  let current = description[kIOPSCurrentCapacityKey] as? Int,
                  let max = description[kIOPSMaxCapacityKey] as? Int,
                  max > 0
            else { continue }
            return min(Double(current) / Double(max), 1)
        }
        return nil
    }

    /// macOS's own estimate, which accounts for recent usage better than we could.
    static func timeRemaining() -> TimeInterval? {
        let seconds = IOPSGetTimeRemainingEstimate()
        guard seconds != kIOPSTimeRemainingUnknown,
              seconds != kIOPSTimeRemainingUnlimited else { return nil }
        return seconds
    }
}
