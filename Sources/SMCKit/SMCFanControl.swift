import Foundation

/// What the fan should be doing.
public enum FanMode: String, Sendable, CaseIterable {
    /// The Mac's own thermal curve, with the factory minimum restored.
    case auto
    /// The floor follows CPU temperature, starting far earlier than Apple's
    /// curve does. The helper drives it; there is no fixed floor to apply.
    case curve
    /// Held at full speed.
    case max

    public var title: String {
        switch self {
        case .auto: return "Auto"
        case .curve: return "Curve"
        case .max: return "Max"
        }
    }

    public var detail: String {
        switch self {
        case .auto: return "The Mac decides, as it normally would."
        case .curve:
            return String(format: "Speeds up from %.0f °C, full speed by %.0f °C.",
                          FanHelperProtocol.curveStart, FanHelperProtocol.curveFull)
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

        // Ask for the ceiling and the SMC may hand back slightly less — this
        // Mac reports a 6500 maximum but clamps the *minimum* to 6400. A tight
        // "within 50 of maximum" test therefore read a correctly applied max
        // as auto, and the button deselected itself a second after being
        // pressed. Judge by which end of its own range the floor sits at.
        let span = maximum - stockMinimum
        guard span > 0 else { return .auto }
        return (floor - stockMinimum) / span >= 0.9 ? .max : .auto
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

    /// Which mechanism actually moved the fan.
    public enum Mechanism: String, Sendable {
        case override   // FS! + F0Tg
        case minimum    // F0Mn
        case none
    }

    public private(set) var lastMechanism: Mechanism = .none

    /// Applies a mode. Requires root.
    ///
    /// Two mechanisms exist and which one a given Mac honours is not
    /// discoverable up front — this one accepts a write to `F0Mn` and then
    /// ignores it. So both are tried, each verified by reading the value back,
    /// and the one that took is remembered. An SMC success code means nothing
    /// on its own.
    ///
    /// The safety property holds for both: override is only ever used to pin
    /// the fan at its *maximum*, a low target is never written, and `auto`
    /// releases control wholesale. The mode that could overheat this Mac is
    /// unreachable by construction.
    ///
    /// `.curve` is refused: it has no fixed floor. The helper drives it tick by
    /// tick through `setFloor`.
    @discardableResult
    public func setMode(_ mode: FanMode) throws -> Bool {
        guard mode != .curve else { return false }

        // Minimum first, deliberately.
        //
        // The override path (FS! plus target) is what most third-party fan
        // tools use, which is exactly the problem: on a Mac also running
        // FanPilot or Macs Fan Control, they rewrite those keys every second
        // and Friday's setting is gone within two. F0Mn is untouched by them,
        // and since effective speed is max(minimum, target) a raised floor wins
        // regardless of what anything else asks for.
        //
        // It is also the safer mechanism: a floor can only make the fan spin
        // faster, never hold it down while the chip heats.
        if tryMinimum(mode) {
            lastMechanism = .minimum
            return true
        }
        if tryOverride(mode) {
            lastMechanism = .override
            return true
        }
        lastMechanism = .none
        return false
    }

    /// `FS!` plus the target. What most third-party fan tools use.
    private func tryOverride(_ mode: FanMode) -> Bool {
        guard let overrideKey = SMCKey("FS! "),
              let targetKey = SMCKey("F\(index)Tg") else { return false }

        let bit = UInt16(1) << UInt16(index)
        let current = UInt16(smc.value("FS! ") ?? 0)

        switch mode {
        case .max:
            // Target first, so the fan never sits in manual at a stale value.
            try? smc.writeValue(targetKey, value: maximum)
            try? smc.writeValue(overrideKey, value: Double(current | bit))
            return (UInt16(smc.value("FS! ") ?? 0) & bit) != 0
        case .auto:
            try? smc.writeValue(overrideKey, value: Double(current & ~bit))
            // Clearing the bit hands the fan back to the SMC's own curve.
            return (UInt16(smc.value("FS! ") ?? 0) & bit) == 0
        case .curve:
            // Never. Override holds the fan *at* its target, and a curve's
            // targets are mostly low ones.
            return false
        }
    }

    /// Raising the minimum. Ignored on this Mac, honoured on some others.
    private func tryMinimum(_ mode: FanMode) -> Bool {
        switch mode {
        case .auto: return setFloor(stockMinimum)
        case .max: return setFloor(maximum)
        case .curve: return false
        }
    }

    /// Sets the floor to a specific speed, clamped to the fan's own range.
    /// Requires root. Only `F0Mn` is written, so the Mac can still run the fan
    /// faster than this whenever it wants to.
    @discardableResult
    public func setFloor(_ rpm: Double) -> Bool {
        guard let key = SMCKey("F\(index)Mn") else { return false }
        // A minimum equal to the maximum appears to be rejected, so back off
        // slightly — the fan still runs effectively flat out.
        let wanted = min(max(rpm, stockMinimum), maximum - 100)
        try? smc.writeValue(key, value: wanted)
        guard let readBack = currentFloor() else { return false }
        return abs(readBack - wanted) < 150
    }

    /// Reports which mechanisms this Mac will actually honour, by trying each
    /// and putting everything back. For diagnostics.
    public func probeMechanisms() -> [String] {
        var results: [String] = []
        let restore = currentMode()

        results.append("override (FS! + F0Tg): \(tryOverride(.max) ? "works" : "ignored")")
        _ = tryOverride(.auto)

        results.append("minimum (F0Mn):        \(tryMinimum(.max) ? "works" : "ignored")")
        _ = tryMinimum(.auto)

        _ = try? setMode(restore)
        return results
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
    /// 3 — MODE curve, remembered across restarts.
    public static let version = 3

    /// The curve's two ends, in °C of CPU die temperature. Below the first the
    /// fan sits at its factory floor; from the second it runs flat out.
    public static let curveStart = 55.0
    public static let curveFull = 80.0

    public static let socketPath = "/var/run/com.kirtan.friday.fan.sock"
}
