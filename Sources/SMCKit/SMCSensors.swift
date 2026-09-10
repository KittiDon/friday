import Foundation

/// A live reading from one SMC sensor.
public struct SMCReading: Sendable {
    public let key: SMCKey
    public let label: String
    public let value: Double
    public let unit: SMCUnit
}

public enum SMCUnit: String, Sendable {
    case celsius = "°C"
    case rpm = "RPM"
    case watts = "W"
    case volts = "V"
    case amps = "A"
    case none = ""
}

/// What one fan reports, and the headroom the SMC will allow.
public struct SMCFan: Sendable {
    public let index: Int
    public let actualRPM: Double
    public let minimumRPM: Double
    public let maximumRPM: Double
    public let targetRPM: Double?

    /// Where this fan sits between its own floor and ceiling, 0...1.
    public var loadFraction: Double {
        let span = maximumRPM - minimumRPM
        guard span > 0 else { return 0 }
        return min(max((actualRPM - minimumRPM) / span, 0), 1)
    }
}

/// Reads the sensor side of the SMC: temperatures, fans, power and voltage.
///
/// Everything here is discovered by enumerating the controller, so this works on
/// any Intel Mac without a per-model lookup table.
public final class SMCSensorReader {
    private let smc: SMCConnection
    private var temperatureKeys: [SMCKey] = []
    private var didDiscover = false

    // Sampling once a second makes redundant SMC calls worth removing: each is
    // an IOKit round trip, and these answers never change while running.
    private var cpuTemperatureKey: String?
    private var cachedFanCount: Int?
    private var cachedFanLimits: [Int: (min: Double, max: Double)] = [:]

    public init(connection: SMCConnection) {
        self.smc = connection
    }

    /// Finds every temperature key the SMC exposes that returns a believable value.
    ///
    /// Intel SMCs advertise plenty of `T…` keys that are wired to nothing and read
    /// 0 °C or garbage, so a key only makes the list if it answers sensibly once.
    @discardableResult
    public func discoverSensors() throws -> [SMCKey] {
        let all = try smc.allKeys()
        temperatureKeys = all.filter { key in
            let name = key.description
            guard name.hasPrefix("T") else { return false }
            guard let info = try? smc.keyInfo(for: key) else { return false }
            guard info.type == .sp78 || info.type == .float32 else { return false }
            guard let value = try? smc.readValue(key) else { return false }
            return Self.isPlausibleTemperature(value)
        }
        didDiscover = true
        return temperatureKeys
    }

    /// A dead or unwired sensor typically pins to 0, a negative, or something absurd.
    static func isPlausibleTemperature(_ value: Double) -> Bool {
        value > 1.0 && value < 125.0
    }

    public func temperatures() -> [SMCReading] {
        if !didDiscover { _ = try? discoverSensors() }
        return temperatureKeys.compactMap { key in
            guard let value = try? smc.readValue(key),
                  Self.isPlausibleTemperature(value) else { return nil }
            return SMCReading(
                key: key,
                label: SMCLabels.name(for: key.description),
                value: value,
                unit: .celsius
            )
        }
    }

    /// The hottest reading right now, which is the number that actually predicts throttling.
    public func hottest() -> SMCReading? {
        temperatures().max { $0.value < $1.value }
    }

    /// A representative CPU temperature, preferring the die sensor over proximity.
    ///
    /// The winning key is remembered: walking the candidate list every tick
    /// costs up to five SMC reads for a value one read can supply.
    public func cpuTemperature() -> Double? {
        if let key = cpuTemperatureKey {
            if let value = smc.value(key), Self.isPlausibleTemperature(value) { return value }
            // The sensor stopped answering; fall through and pick again.
            cpuTemperatureKey = nil
        }

        for candidate in ["TC0D", "TC0E", "TC0F", "TCXC", "TC0P"] {
            if let value = smc.value(candidate), Self.isPlausibleTemperature(value) {
                cpuTemperatureKey = candidate
                return value
            }
        }
        return hottest()?.value
    }

    public func fanCount() -> Int {
        if let cachedFanCount { return cachedFanCount }
        guard let count = smc.value("FNum") else { return 0 }
        cachedFanCount = Int(count)
        return Int(count)
    }

    public func fans() -> [SMCFan] {
        (0..<fanCount()).compactMap { fan(at: $0) }
    }

    public func fan(at index: Int) -> SMCFan? {
        guard let actual = smc.value("F\(index)Ac") else { return nil }

        // The ceiling is fixed in hardware. The floor can be moved by the fan
        // helper, so it is re-read rather than cached — but the maximum is not.
        let limits: (min: Double, max: Double)
        if let cached = cachedFanLimits[index] {
            limits = (smc.value("F\(index)Mn") ?? cached.min, cached.max)
        } else {
            let discovered = (
                min: smc.value("F\(index)Mn") ?? 0,
                max: smc.value("F\(index)Mx") ?? 0
            )
            cachedFanLimits[index] = discovered
            limits = discovered
        }

        return SMCFan(
            index: index,
            actualRPM: actual,
            minimumRPM: limits.min,
            maximumRPM: limits.max,
            targetRPM: nil
        )
    }

    /// Total system power draw in watts, when the SMC reports it.
    public func systemPower() -> Double? {
        smc.value("PSTR") ?? smc.value("PDTR")
    }
}

/// Human names for the SMC keys worth showing. Anything unlisted falls back to
/// its raw key, which is more honest than inventing a label.
public enum SMCLabels {
    private static let names: [String: String] = [
        "TC0P": "CPU proximity",
        "TC0D": "CPU die",
        "TC0E": "CPU die (PECI)",
        "TC0F": "CPU die (filtered)",
        "TCXC": "CPU core",
        "TCXc": "CPU core (alt)",
        "TC1C": "CPU core 1",
        "TC2C": "CPU core 2",
        "TC3C": "CPU core 3",
        "TC4C": "CPU core 4",
        "TCGC": "Integrated GPU",
        "TG0P": "GPU proximity",
        "TG0D": "GPU die",
        "TM0P": "Memory proximity",
        "Ts0P": "Palm rest",
        "Ts0S": "Bottom case",
        "Ta0P": "Airflow / ambient",
        "TA0P": "Ambient",
        "TB0T": "Battery",
        "TB1T": "Battery 2",
        "TB2T": "Battery 3",
        "TW0P": "Wi-Fi / Airport",
        "TH0P": "Drive bay",
        "TN0P": "Northbridge",
        "TN0D": "Northbridge die",
        "TL0P": "Display panel",
        "TPCD": "Platform controller hub",
        "TCSA": "CPU system agent",
        "TCHP": "Chipset"
    ]

    public static func name(for key: String) -> String {
        names[key] ?? key
    }
}
