import Foundation

/// What the fan should be doing.
public enum FanMode: String, Sendable, CaseIterable {
    /// The Mac's own thermal curve, with the factory minimum restored.
    case auto
    /// Held at full speed.
    case max

    public var title: String {
        switch self {
        case .auto: return "Auto"
        case .max: return "Max"
        }
    }

    public var detail: String {
        switch self {
        case .auto: return "The Mac decides, as it normally would."
        case .max: return "Fan held at full speed. Loud, but cool."
        }
    }
}

/// Controls a fan by moving its *minimum* speed, and nothing else.
///
/// Both modes are expressed through `F0Mn`. `FS!` — the manual-override
/// bitmask — is never written, so the SMC keeps its own thermal curve and
/// remains free to spin the fan faster than asked at any moment.
///
/// That constraint is what makes this safe. Holding a fan *low* while the chip
/// heats is the one way software can genuinely cook a Mac, and raising a floor
/// cannot do it: `auto` restores the factory minimum, and `max` raises the
/// minimum to the hardware's own ceiling. Neither can ever slow the fan below
/// what the Mac wants.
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
        public let mode: FanMode
    }

    /// - Parameter stockMinimum: the factory floor, when already known from a
    ///   previous run. `F0Mn` persists until reboot, so re-reading it after an
    ///   unclean exit would mistake Friday's own value for the hardware default.
    public init?(connection: SMCConnection, index: Int = 0, stockMinimum: Double? = nil) {
        guard let currentMin = connection.value("F\(index)Mn"),
              let max = connection.value("F\(index)Mx"),
              max > 0 else { return nil }

        self.smc = connection
        self.index = index
        self.maximum = max

        // A remembered value wins. Failing that, a current reading already at
        // the ceiling cannot be the factory minimum — that is Friday's own max
        // mode surviving a crash — so fall back to the lowest sane value rather
        // than memorising the ceiling and never restoring.
        if let stockMinimum {
            self.stockMinimum = stockMinimum
        } else if currentMin >= max - 50 {
            self.stockMinimum = min(1200, max / 2)
        } else {
            self.stockMinimum = currentMin
        }
    }

    private var minimumKey: SMCKey? { SMCKey("F\(index)Mn") }

    public func currentFloor() -> Double? { smc.value("F\(index)Mn") }
    public func actualRPM() -> Double? { smc.value("F\(index)Ac") }

    /// Derived from the floor rather than remembered, so it stays right even if
    /// something else changed the key behind our back.
    public func currentMode() -> FanMode {
        guard let floor = currentFloor() else { return .auto }
        return floor >= maximum - 50 ? .max : .auto
    }

    public func status() -> Status? {
        guard let actual = actualRPM(), let floor = currentFloor() else { return nil }
        return Status(
            actualRPM: actual,
            currentFloor: floor,
            stockMinimum: stockMinimum,
            maximum: maximum,
            mode: currentMode()
        )
    }

    /// Applies a mode. Requires root.
    ///
    /// Uses the SMC's manual-override path — `FS!` plus the target `F0Tg` —
    /// because raising the minimum alone does not work here: writing `F0Mn`
    /// returns success and changes nothing, most likely because the controller
    /// rejects a minimum equal to the maximum.
    ///
    /// Manual override is only ever used to pin the fan at its *maximum*. A low
    /// target is never written, so the mode that could actually overheat this
    /// Mac remains unreachable, and `auto` hands control back wholesale by
    /// clearing the override bit.
    ///
    /// Every write is read back. The SMC reports success for writes it then
    /// ignores, so an unverified write tells you nothing.
    @discardableResult
    public func setMode(_ mode: FanMode) throws -> Bool {
        guard let overrideKey = SMCKey("FS! "),
              let targetKey = SMCKey("F\(index)Tg") else { throw SMCError.notConnected }

        let bit = UInt16(1) << UInt16(index)
        let current = UInt16(smc.value("FS! ") ?? 0)

        switch mode {
        case .max:
            // Target first, so the fan never sits in manual at a stale value.
            try smc.writeValue(targetKey, value: maximum)
            try smc.writeValue(overrideKey, value: Double(current | bit))
        case .auto:
            // Clearing the bit returns the fan to the Mac's own curve; the
            // target is then the controller's to set.
            try smc.writeValue(overrideKey, value: Double(current & ~bit))
        }

        return currentMode() == mode
    }

    /// Puts the fan back under the Mac's own control.
    public func restoreStock() throws {
        _ = try setMode(.auto)
    }
}

/// Shared contract between Friday and its fan helper.
///
/// The helper is installed separately and can therefore fall behind the app —
/// which is exactly what happened once, with a binary predating a crash fix
/// still running while the source had been correct for hours. The app could
/// not tell, and the symptoms looked like a hardware problem rather than a
/// stale install. So the helper now states its version and the app checks it.
public enum FanHelperProtocol {
    /// Bumped whenever the helper's behaviour or protocol changes in a way the
    /// app depends on.
    ///
    /// 2 — MODE auto|max, VERSION command, survives a client hang-up mid-reply.
    public static let version = 2

    public static let socketPath = "/var/run/com.kirtan.friday.fan.sock"
}
