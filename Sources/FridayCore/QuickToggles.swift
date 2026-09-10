import Foundation
import AppKit

/// One-click system actions.
///
/// Each is something macOS can already do but buries. Nothing here is
/// destructive without asking: emptying the Trash goes through Finder, which
/// shows its own confirmation.
public struct QuickToggle: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let symbol: String
    public let action: @Sendable () -> Void
}

public enum QuickToggles {
    public static var all: [QuickToggle] {
        [
            QuickToggle(id: "trash", title: "Empty Trash", symbol: "trash") {
                // Through Finder, so its confirmation dialog is shown.
                runAppleScript(#"tell application "Finder" to empty trash"#)
            },
            QuickToggle(id: "lock", title: "Lock screen", symbol: "lock") {
                runAppleScript(#"tell application "System Events" to keystroke "q" using {command down, control down}"#)
            },
            // Turns the screen off; the Mac itself stays awake.
            QuickToggle(id: "display", title: "Display", symbol: "display") {
                shell("/usr/bin/pmset", ["displaysleepnow"])
            }
        ]
    }

    @discardableResult
    private static func shell(_ path: String, _ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        do {
            try process.run()
            return true
        } catch {
            return false
        }
    }

    private static func runAppleScript(_ source: String) {
        // osascript rather than NSAppleScript: it needs no Automation
        // entitlement negotiation from inside an unsigned bundle.
        shell("/usr/bin/osascript", ["-e", source])
    }
}
