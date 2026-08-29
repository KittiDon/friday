import Foundation
import AppKit
import ApplicationServices

public struct SwitchableWindow: Identifiable, Sendable {
    public let id: CGWindowID
    public let title: String
    public let appName: String
    public let pid: pid_t
    public let bounds: CGRect

    public var displayTitle: String {
        title.isEmpty ? appName : title
    }
}

/// Lists and activates open windows.
///
/// Titles come from the window server rather than screen captures. That is a
/// deliberate choice for this Mac: live thumbnails mean continuous GPU capture,
/// which Intel HD 6000 under OpenCore handles poorly and which would cost
/// battery for decoration. Titles are cheap, exact, and searchable.
public final class WindowSwitcher {
    public init() {}

    /// Every ordinary window on screen, in front-to-back order.
    public func windows() -> [SwitchableWindow] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let raw = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        var result: [SwitchableWindow] = []
        let ownPID = ProcessInfo.processInfo.processIdentifier

        for entry in raw {
            // Layer 0 is the normal window layer; anything else is chrome,
            // menu bar items, or overlays.
            guard let layer = entry[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
            guard let number = entry[kCGWindowNumber as String] as? CGWindowID,
                  let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                  pid != ownPID else { continue }

            let appName = entry[kCGWindowOwnerName as String] as? String ?? ""
            let title = entry[kCGWindowName as String] as? String ?? ""
            guard !appName.isEmpty else { continue }

            var bounds = CGRect.zero
            if let dictionary = entry[kCGWindowBounds as String] as? [String: Any] {
                bounds = CGRect(
                    x: dictionary["X"] as? CGFloat ?? 0,
                    y: dictionary["Y"] as? CGFloat ?? 0,
                    width: dictionary["Width"] as? CGFloat ?? 0,
                    height: dictionary["Height"] as? CGFloat ?? 0
                )
            }
            // Skip slivers: tooltips and helper windows that are not worth switching to.
            guard bounds.width > 120, bounds.height > 80 else { continue }

            result.append(SwitchableWindow(
                id: number,
                title: title,
                appName: appName,
                pid: pid,
                bounds: bounds
            ))
        }
        return result
    }

    public func icon(for window: SwitchableWindow) -> NSImage? {
        NSRunningApplication(processIdentifier: window.pid)?.icon
    }

    /// Brings a window to the front.
    ///
    /// Activating the app alone would only raise its frontmost window, so the
    /// specific one is raised through the Accessibility API first.
    @discardableResult
    public func activate(_ window: SwitchableWindow) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: window.pid) else { return false }

        if Accessibility.isTrusted {
            raiseViaAccessibility(window)
        }
        return app.activate(options: [.activateAllWindows])
    }

    private func raiseViaAccessibility(_ target: SwitchableWindow) {
        let application = AXUIElementCreateApplication(target.pid)

        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            application, kAXWindowsAttribute as CFString, &value
        ) == .success, let windows = value as? [AXUIElement] else { return }

        // Match on title where possible, falling back to position — two windows
        // of one app can share a title, but not a top-left corner.
        for window in windows {
            var titleValue: CFTypeRef?
            AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &titleValue)
            let title = titleValue as? String ?? ""

            if !target.title.isEmpty, title == target.title {
                AXUIElementPerformAction(window, kAXRaiseAction as CFString)
                return
            }
        }

        for window in windows where matchesPosition(window, target) {
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            return
        }
    }

    private func matchesPosition(_ window: AXUIElement, _ target: SwitchableWindow) -> Bool {
        var positionValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            window, kAXPositionAttribute as CFString, &positionValue
        ) == .success else { return false }

        var origin = CGPoint.zero
        AXValueGetValue(positionValue as! AXValue, .cgPoint, &origin)
        return abs(origin.x - target.bounds.origin.x) < 4
            && abs(origin.y - target.bounds.origin.y) < 4
    }
}
