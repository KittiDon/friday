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
            QuickToggle(id: "appearance", title: "Light / Dark", symbol: "circle.lefthalf.filled") {
                runAppleScript("""
                tell application "System Events" to tell appearance preferences \
                to set dark mode to not dark mode
                """)
            },
            QuickToggle(id: "hidden", title: "Hidden files", symbol: "eye") {
                toggleHiddenFiles()
            },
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
            },
            QuickToggle(id: "finder", title: "Restart Finder", symbol: "arrow.clockwise") {
                shell("/usr/bin/killall", ["Finder"])
            },
            QuickToggle(id: "dock", title: "Restart Dock", symbol: "dock.rectangle") {
                shell("/usr/bin/killall", ["Dock"])
            },
            QuickToggle(id: "eject", title: "Eject disks", symbol: "eject") {
                runAppleScript(#"tell application "Finder" to eject (every disk whose ejectable is true)"#)
            }
        ]
    }

    /// Reads the current Finder setting and flips it, rather than assuming.
    private static func toggleHiddenFiles() {
        let current = UserDefaults(suiteName: "com.apple.finder")?
            .bool(forKey: "AppleShowAllFiles") ?? false
        shell("/usr/bin/defaults", [
            "write", "com.apple.finder", "AppleShowAllFiles", "-bool", current ? "false" : "true"
        ])
        shell("/usr/bin/killall", ["Finder"])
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
