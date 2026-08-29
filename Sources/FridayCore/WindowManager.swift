import Foundation
import AppKit
import ApplicationServices

/// Where a window should be put.
///
/// Every case is a fraction of the target screen's visible frame, so the same
/// definitions work on any display size without special-casing.
public enum WindowSlot: String, CaseIterable, Sendable {
    case leftHalf, rightHalf, topHalf, bottomHalf
    case topLeft, topRight, bottomLeft, bottomRight
    case leftThird, centerThird, rightThird
    case leftTwoThirds, rightTwoThirds
    case maximize, center
    case nextDisplay, previousDisplay

    public var title: String {
        switch self {
        case .leftHalf: return "Left half"
        case .rightHalf: return "Right half"
        case .topHalf: return "Top half"
        case .bottomHalf: return "Bottom half"
        case .topLeft: return "Top left"
        case .topRight: return "Top right"
        case .bottomLeft: return "Bottom left"
        case .bottomRight: return "Bottom right"
        case .leftThird: return "Left third"
        case .centerThird: return "Centre third"
        case .rightThird: return "Right third"
        case .leftTwoThirds: return "Left two thirds"
        case .rightTwoThirds: return "Right two thirds"
        case .maximize: return "Maximise"
        case .center: return "Centre"
        case .nextDisplay: return "Next display"
        case .previousDisplay: return "Previous display"
        }
    }

    /// Position and size as fractions of the visible frame, origin top-left.
    /// `nil` for the cases that are not a simple rectangle.
    var fractions: CGRect? {
        switch self {
        case .leftHalf:       return CGRect(x: 0,     y: 0,   width: 0.5,      height: 1)
        case .rightHalf:      return CGRect(x: 0.5,   y: 0,   width: 0.5,      height: 1)
        case .topHalf:        return CGRect(x: 0,     y: 0,   width: 1,        height: 0.5)
        case .bottomHalf:     return CGRect(x: 0,     y: 0.5, width: 1,        height: 0.5)
        case .topLeft:        return CGRect(x: 0,     y: 0,   width: 0.5,      height: 0.5)
        case .topRight:       return CGRect(x: 0.5,   y: 0,   width: 0.5,      height: 0.5)
        case .bottomLeft:     return CGRect(x: 0,     y: 0.5, width: 0.5,      height: 0.5)
        case .bottomRight:    return CGRect(x: 0.5,   y: 0.5, width: 0.5,      height: 0.5)
        case .leftThird:      return CGRect(x: 0,     y: 0,   width: 1.0 / 3,  height: 1)
        case .centerThird:    return CGRect(x: 1.0/3, y: 0,   width: 1.0 / 3,  height: 1)
        case .rightThird:     return CGRect(x: 2.0/3, y: 0,   width: 1.0 / 3,  height: 1)
        case .leftTwoThirds:  return CGRect(x: 0,     y: 0,   width: 2.0 / 3,  height: 1)
        case .rightTwoThirds: return CGRect(x: 1.0/3, y: 0,   width: 2.0 / 3,  height: 1)
        case .maximize:       return CGRect(x: 0,     y: 0,   width: 1,        height: 1)
        case .center:         return CGRect(x: 0.125, y: 0.1, width: 0.75,     height: 0.8)
        case .nextDisplay, .previousDisplay: return nil
        }
    }
}

/// Moves and resizes the frontmost window through the Accessibility API.
public final class WindowManager {
    public init() {}

    @discardableResult
    public func apply(_ slot: WindowSlot) -> Bool {
        guard Accessibility.isTrusted, let window = focusedWindow() else { return false }

        switch slot {
        case .nextDisplay:
            return move(window, byDisplays: 1)
        case .previousDisplay:
            return move(window, byDisplays: -1)
        default:
            guard let fractions = slot.fractions,
                  let screen = screen(containing: window) else { return false }
            return setFrame(window, to: rect(fractions, in: screen))
        }
    }

    // MARK: Window lookup

    private func focusedWindow() -> AXUIElement? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let element = AXUIElementCreateApplication(app.processIdentifier)

        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(
            element,
            kAXFocusedWindowAttribute as CFString,
            &value
        )
        guard result == .success, let window = value else { return nil }
        // CFTypeRef to AXUIElement is safe here: the attribute is documented to
        // return one, and a non-.success result was already rejected.
        return (window as! AXUIElement)
    }

    private func currentFrame(_ window: AXUIElement) -> CGRect? {
        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?

        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &positionValue) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeValue) == .success
        else { return nil }

        var origin = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(positionValue as! AXValue, .cgPoint, &origin)
        AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
        return CGRect(origin: origin, size: size)
    }

    // MARK: Geometry
    //
    // AppKit measures screens from the bottom-left of the primary display; the
    // Accessibility API measures from the top-left. Everything below converts
    // between the two, which is the only genuinely fiddly part of this file.

    private var globalHeight: CGFloat {
        NSScreen.screens.first?.frame.maxY ?? 0
    }

    private func axFrame(of screen: NSScreen) -> CGRect {
        let visible = screen.visibleFrame
        return CGRect(
            x: visible.origin.x,
            y: globalHeight - visible.origin.y - visible.height,
            width: visible.width,
            height: visible.height
        )
    }

    private func screen(containing window: AXUIElement) -> NSScreen? {
        guard let frame = currentFrame(window) else { return NSScreen.main }
        let center = CGPoint(x: frame.midX, y: frame.midY)

        // Compare in AX coordinates so the window's own numbers can be used directly.
        for screen in NSScreen.screens where axFrame(of: screen).contains(center) {
            return screen
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private func rect(_ fractions: CGRect, in screen: NSScreen) -> CGRect {
        let area = axFrame(of: screen)
        return CGRect(
            x: area.origin.x + area.width * fractions.origin.x,
            y: area.origin.y + area.height * fractions.origin.y,
            width: area.width * fractions.width,
            height: area.height * fractions.height
        ).integral
    }

    @discardableResult
    private func setFrame(_ window: AXUIElement, to frame: CGRect) -> Bool {
        var origin = frame.origin
        var size = frame.size

        // Size, then position, then size again. Apps with a minimum size clamp
        // the first attempt, and the second pass lands correctly once the
        // window is already in the right place.
        if let value = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value)
        }
        if let value = AXValueCreate(.cgPoint, &origin) {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
        }
        if let value = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value)
        }
        return true
    }

    private func move(_ window: AXUIElement, byDisplays offset: Int) -> Bool {
        let screens = NSScreen.screens
        guard screens.count > 1,
              let current = screen(containing: window),
              let index = screens.firstIndex(of: current) else { return false }

        let target = screens[(index + offset + screens.count) % screens.count]

        // Keep the window's proportions on the new screen rather than its pixels,
        // which matters when displays differ in size.
        guard let frame = currentFrame(window) else { return false }
        let from = axFrame(of: current)
        guard from.width > 0, from.height > 0 else { return false }

        let fractions = CGRect(
            x: (frame.origin.x - from.origin.x) / from.width,
            y: (frame.origin.y - from.origin.y) / from.height,
            width: min(frame.width / from.width, 1),
            height: min(frame.height / from.height, 1)
        )
        return setFrame(window, to: rect(fractions, in: target))
    }
}
