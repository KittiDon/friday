import Foundation
import Carbon.HIToolbox

/// A global keyboard shortcut.
public struct Shortcut: Sendable, Hashable {
    public let keyCode: UInt32
    public let modifiers: UInt32
    public let display: String

    public init(keyCode: UInt32, modifiers: UInt32, display: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.display = display
    }
}

/// Registers system-wide hotkeys through Carbon.
///
/// Carbon is ancient but `RegisterEventHotKey` remains the supported way to
/// claim a global shortcut, and unlike a CGEventTap it needs no Accessibility
/// permission just to listen. The permission is still required to *move*
/// windows — see `WindowManager`.
@MainActor
public final class HotKeyManager {
    public static let shared = HotKeyManager()

    private var handlers: [UInt32: () -> Void] = [:]
    private var registered: [UInt32: EventHotKeyRef] = [:]
    private var nextID: UInt32 = 1
    private var eventHandler: EventHandlerRef?

    private init() {}

    /// Claims a shortcut. Returns false when another app already owns it.
    @discardableResult
    public func register(_ shortcut: Shortcut, action: @escaping () -> Void) -> Bool {
        installEventHandlerIfNeeded()

        let id = nextID
        nextID += 1

        var hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
        var reference: EventHotKeyRef?

        let status = RegisterEventHotKey(
            shortcut.keyCode,
            shortcut.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &reference
        )

        guard status == noErr, let reference else { return false }
        registered[id] = reference
        handlers[id] = action
        return true
    }

    public func unregisterAll() {
        for reference in registered.values { UnregisterEventHotKey(reference) }
        registered.removeAll()
        handlers.removeAll()
    }

    fileprivate func fire(_ id: UInt32) {
        handlers[id]?()
    }

    private static let signature: OSType = 0x46524459  // 'FRDY'

    private func installEventHandlerIfNeeded() {
        guard eventHandler == nil else { return }

        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        InstallEventHandler(GetApplicationEventTarget(), hotKeyCallback, 1, &spec, nil, &eventHandler)
    }
}

/// Carbon delivers hotkeys on the main event loop, so asserting main-actor
/// isolation here is a statement of fact rather than a shortcut.
private let hotKeyCallback: EventHandlerUPP = { _, event, _ in
    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
    )
    guard status == noErr else { return status }

    MainActor.assumeIsolated {
        HotKeyManager.shared.fire(hotKeyID.id)
    }
    return noErr
}

// MARK: - Defaults

public enum WindowShortcuts {
    private static let controlOption = UInt32(controlKey | optionKey)

    /// The default bindings, chosen to avoid macOS's own reserved combinations.
    public static let defaults: [(slot: WindowSlot, shortcut: Shortcut)] = [
        (.leftHalf,        key(UInt32(kVK_LeftArrow),  "⌃⌥←")),
        (.rightHalf,       key(UInt32(kVK_RightArrow), "⌃⌥→")),
        (.maximize,        key(UInt32(kVK_UpArrow),    "⌃⌥↑")),
        (.center,          key(UInt32(kVK_DownArrow),  "⌃⌥↓")),
        (.topLeft,         key(UInt32(kVK_ANSI_U),     "⌃⌥U")),
        (.topRight,        key(UInt32(kVK_ANSI_I),     "⌃⌥I")),
        (.bottomLeft,      key(UInt32(kVK_ANSI_J),     "⌃⌥J")),
        (.bottomRight,     key(UInt32(kVK_ANSI_K),     "⌃⌥K")),
        (.leftThird,       key(UInt32(kVK_ANSI_D),     "⌃⌥D")),
        (.centerThird,     key(UInt32(kVK_ANSI_F),     "⌃⌥F")),
        (.rightThird,      key(UInt32(kVK_ANSI_G),     "⌃⌥G")),
        (.nextDisplay,     key(UInt32(kVK_ANSI_RightBracket), "⌃⌥]")),
        (.previousDisplay, key(UInt32(kVK_ANSI_LeftBracket),  "⌃⌥["))
    ]

    private static func key(_ code: UInt32, _ display: String) -> Shortcut {
        Shortcut(keyCode: code, modifiers: controlOption, display: display)
    }
}
