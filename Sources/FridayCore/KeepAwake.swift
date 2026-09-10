import Foundation
import IOKit.pwr_mgt
import Combine

/// Stops the Mac going to sleep.
///
/// Uses a power assertion, which is the supported mechanism — the display and
/// the machine still behave normally in every other respect, and the assertion
/// dies with the process, so Friday crashing cannot leave a Mac permanently
/// awake.
@MainActor
public final class KeepAwake: ObservableObject {
    @Published public private(set) var isActive = false
    @Published public private(set) var expiresAt: Date?

    private var assertionID: IOPMAssertionID = 0
    private var timer: Timer?

    public enum Duration: String, CaseIterable, Identifiable, Sendable {
        case indefinite = "Until I stop"
        case thirtyMinutes = "30 min"
        case oneHour = "1 hour"
        case threeHours = "3 hours"

        public var id: String { rawValue }

        var seconds: TimeInterval? {
            switch self {
            case .indefinite: return nil
            case .thirtyMinutes: return 30 * 60
            case .oneHour: return 60 * 60
            case .threeHours: return 3 * 60 * 60
            }
        }
    }

    public init() {}

    deinit {
        if assertionID != 0 { IOPMAssertionRelease(assertionID) }
    }

    public func start(_ duration: Duration) {
        stop()

        var identifier: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "Friday — keeping this Mac awake" as CFString,
            &identifier
        )
        guard result == kIOReturnSuccess else { return }

        assertionID = identifier
        isActive = true

        guard let seconds = duration.seconds else {
            expiresAt = nil
            return
        }

        expiresAt = Date().addingTimeInterval(seconds)
        timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { _ in
            Task { @MainActor [weak self] in self?.stop() }
        }
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
        if assertionID != 0 {
            IOPMAssertionRelease(assertionID)
            assertionID = 0
        }
        isActive = false
        expiresAt = nil
    }

    public func toggle(_ duration: Duration) {
        isActive ? stop() : start(duration)
    }

    /// Time left, for the panel to display.
    public var remaining: TimeInterval? {
        guard let expiresAt else { return nil }
        return max(0, expiresAt.timeIntervalSinceNow)
    }
}
