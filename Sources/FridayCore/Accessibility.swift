import Foundation
import AppKit
import ApplicationServices

/// The Accessibility permission gate.
///
/// Window snapping cannot work without it: moving another app's windows means
/// driving its AX elements, and macOS guards that behind an explicit grant.
public enum Accessibility {
    public static var isTrusted: Bool {
        AXIsProcessTrusted()
    }

    /// Asks macOS to show the permission prompt.
    ///
    /// Only shows a dialog the first time. Afterwards the user has to go to
    /// System Settings themselves, which is what `openSettings` is for.
    @discardableResult
    public static func request() -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    public static func openSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        guard let url else { return }
        NSWorkspace.shared.open(url)
    }
}
