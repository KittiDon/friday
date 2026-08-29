import Foundation

/// Raises a fan's *minimum* speed, and nothing else.
///
/// The deliberate design constraint: Friday writes `F0Mn` and never touches
/// `FS!` (the manual-override bitmask) or `F0Tg` (the target). That means the
/// SMC keeps its own thermal curve and remains free to spin the fan *faster*
/// than asked at any moment — Friday can only stop it idling too low.
///
/// Seizing manual control is the one way software can genuinely overheat a Mac,
/// by holding the fan slow while the chip cooks. That capability is not
/// implemented here, on purpose.
public final class SMCFanController {
    private let smc: SMCConnection
    private let index: Int

    /// The fan's factory minimum, captured before Friday changed anything.
    public let stockMinimum: Double
    public let maximum: Double

    public struct Status: Sendable {
        public let actualRPM: Double
        public let currentFloor: Double
        public let stockMinimum: Double
        public let maximum: Double
        public var isModified: Bool { currentFloor > stockMinimum + 1 }
    }

    /// - Parameter stockMinimum: the factory floor, when it is already known
    ///   from a previous run. Passing it matters because `F0Mn` persists until
    ///   reboot, so re-reading it after a crash would mistake Friday's own
    ///   value for the hardware default and never restore properly.
    public init?(connection: SMCConnection, index: Int = 0, stockMinimum: Double? = nil) {
        guard let currentMin = connection.value("F\(index)Mn"),
              let max = connection.value("F\(index)Mx"),
              max > 0 else { return nil }

        self.smc = connection
        self.index = index
        self.maximum = max
        self.stockMinimum = stockMinimum ?? currentMin
    }

    private var minimumKey: SMCKey? { SMCKey("F\(index)Mn") }

    public func currentFloor() -> Double? {
        smc.value("F\(index)Mn")
    }

    public func actualRPM() -> Double? {
        smc.value("F\(index)Ac")
    }

    public func status() -> Status? {
        guard let actual = actualRPM(), let floor = currentFloor() else { return nil }
        return Status(
            actualRPM: actual,
            currentFloor: floor,
            stockMinimum: stockMinimum,
            maximum: maximum
        )
    }

    /// Clamps a requested floor into the range the hardware itself reports.
    public func clamp(_ rpm: Double) -> Double {
        min(max(rpm, stockMinimum), maximum)
    }

    /// Sets the floor. Returns the value actually applied after clamping.
    ///
    /// Requires root.
    @discardableResult
    public func setFloor(_ rpm: Double) throws -> Double {
        guard let key = minimumKey else { throw SMCError.notConnected }
        let target = clamp(rpm)
        try smc.writeValue(key, value: target)
        return target
    }

    /// Puts the fan back exactly as the hardware shipped it.
    public func restoreStock() throws {
        guard let key = minimumKey else { throw SMCError.notConnected }
        try smc.writeValue(key, value: stockMinimum)
    }
}
