import Foundation
import AppKit
import Carbon.HIToolbox
import Combine

public struct Snippet: Identifiable, Codable, Sendable, Equatable {
    public var id: UUID
    /// What you type, e.g. ";addr".
    public var trigger: String
    /// What it becomes. Supports {date}, {time}, {clipboard}.
    public var expansion: String
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        trigger: String,
        expansion: String,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.trigger = trigger
        self.expansion = expansion
        self.isEnabled = isEnabled
    }

    public var preview: String {
        let single = expansion.replacingOccurrences(of: "\n", with: " ")
        return single.count > 46 ? String(single.prefix(46)) + "…" : single
    }
}

/// Expands short triggers into longer text, anywhere you type.
///
/// Watches keystrokes with a listen-only event tap, so it observes rather than
/// intercepts — normal typing is never delayed or swallowed. When a trigger
/// matches, it deletes what you typed and synthesises the replacement.
@MainActor
public final class SnippetEngine: ObservableObject {
    @Published public private(set) var snippets: [Snippet] = []
    @Published public private(set) var isRunning = false
    @Published public private(set) var lastExpanded: String?

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var buffer = ""
    private var lastKeystroke = Date.distantPast

    private let storeURL: URL

    /// Typing resets after a pause: a trigger has to be typed as one word.
    private static let bufferTimeout: TimeInterval = 3.0
    private static let maxBufferLength = 40

    public init() {
        let support = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Friday", isDirectory: true)
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        storeURL = support.appendingPathComponent("snippets.json")
        load()
    }

    deinit {
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
    }

    // MARK: Lifecycle

    /// Starts watching. Returns false when Accessibility has not been granted.
    @discardableResult
    public func start() -> Bool {
        guard !isRunning else { return true }
        guard Accessibility.isTrusted else { return false }

        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let reference = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,     // observe only; never swallow a keystroke
            eventsOfInterest: mask,
            callback: snippetTapCallback,
            userInfo: reference
        ) else { return false }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        self.tap = tap
        self.runLoopSource = source
        isRunning = true
        return true
    }

    public func stop() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        tap = nil
        runLoopSource = nil
        buffer = ""
        isRunning = false
    }

    /// macOS disables a tap that takes too long; this puts it back.
    fileprivate func reenable() {
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    // MARK: Keystroke handling

    fileprivate func handle(_ event: CGEvent) {
        let now = Date()
        if now.timeIntervalSince(lastKeystroke) > Self.bufferTimeout { buffer = "" }
        lastKeystroke = now

        // Any modifier combination means a command, not typing.
        let flags = event.flags
        if flags.contains(.maskCommand) || flags.contains(.maskControl) {
            buffer = ""
            return
        }

        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &length, unicodeString: &characters)

        guard length > 0 else { return }
        let typed = String(utf16CodeUnits: characters, count: length)

        // Whitespace and control characters end a word.
        guard !typed.contains(where: { $0.isWhitespace || $0.isNewline }) else {
            buffer = ""
            return
        }

        // Backspace: keep the buffer honest rather than letting it drift.
        if event.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_Delete) {
            if !buffer.isEmpty { buffer.removeLast() }
            return
        }

        buffer.append(typed)
        if buffer.count > Self.maxBufferLength {
            buffer = String(buffer.suffix(Self.maxBufferLength))
        }

        matchAndExpand()
    }

    private func matchAndExpand() {
        guard let snippet = snippets.first(where: { $0.isEnabled && buffer.hasSuffix($0.trigger) })
        else { return }

        let replacement = Self.resolve(snippet.expansion)
        let triggerLength = snippet.trigger.count
        buffer = ""

        // Let the app finish handling the keystroke that completed the trigger
        // before deleting it, otherwise the backspaces race the character.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
            Self.deleteBackward(times: triggerLength)
            Self.type(replacement)
            self?.lastExpanded = snippet.trigger
        }
    }

    // MARK: Synthesis

    private static func deleteBackward(times: Int) {
        guard times > 0 else { return }
        let source = CGEventSource(stateID: .combinedSessionState)
        for _ in 0..<times {
            let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Delete), keyDown: true)
            let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Delete), keyDown: false)
            down?.post(tap: .cgSessionEventTap)
            up?.post(tap: .cgSessionEventTap)
        }
    }

    /// Types text by posting unicode directly, so it works regardless of the
    /// user's keyboard layout.
    private static func type(_ text: String) {
        let source = CGEventSource(stateID: .combinedSessionState)
        // Long expansions are chunked; a single event has a practical limit.
        for chunk in Array(text).chunked(into: 16) {
            let characters = Array(String(chunk).utf16)
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
            else { continue }
            down.keyboardSetUnicodeString(stringLength: characters.count, unicodeString: characters)
            up.keyboardSetUnicodeString(stringLength: characters.count, unicodeString: characters)
            down.post(tap: .cgSessionEventTap)
            up.post(tap: .cgSessionEventTap)
        }
    }

    /// Substitutes the supported placeholders.
    static func resolve(_ template: String) -> String {
        var result = template

        let dateFormatter = DateFormatter()
        dateFormatter.dateStyle = .medium
        dateFormatter.timeStyle = .none
        result = result.replacingOccurrences(of: "{date}", with: dateFormatter.string(from: Date()))

        let timeFormatter = DateFormatter()
        timeFormatter.dateStyle = .none
        timeFormatter.timeStyle = .short
        result = result.replacingOccurrences(of: "{time}", with: timeFormatter.string(from: Date()))

        if result.contains("{clipboard}") {
            let clipboard = NSPasteboard.general.string(forType: .string) ?? ""
            result = result.replacingOccurrences(of: "{clipboard}", with: clipboard)
        }
        return result
    }

    // MARK: Editing

    public func add(_ snippet: Snippet) {
        snippets.append(snippet)
        save()
    }

    public func remove(_ snippet: Snippet) {
        snippets.removeAll { $0.id == snippet.id }
        save()
    }

    public func toggle(_ snippet: Snippet) {
        guard let index = snippets.firstIndex(where: { $0.id == snippet.id }) else { return }
        snippets[index].isEnabled.toggle()
        save()
    }

    // MARK: Persistence

    private func save() {
        guard let data = try? JSONEncoder().encode(snippets) else { return }
        try? data.write(to: storeURL, options: .atomic)
    }

    private func load() {
        guard let data = try? Data(contentsOf: storeURL),
              let decoded = try? JSONDecoder().decode([Snippet].self, from: data) else {
            snippets = Self.starterSet
            return
        }
        snippets = decoded
    }

    /// A couple of examples, so the feature explains itself on first run.
    private static var starterSet: [Snippet] {
        [
            Snippet(trigger: ";date", expansion: "{date}"),
            Snippet(trigger: ";now", expansion: "{date} at {time}"),
            Snippet(trigger: ";shrug", expansion: "¯\\_(ツ)_/¯")
        ]
    }
}

// MARK: - Event tap callback

private func snippetTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let engine = Unmanaged<SnippetEngine>.fromOpaque(userInfo).takeUnretainedValue()

    // Event taps run on the main run loop, so this isolation is real.
    MainActor.assumeIsolated {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            engine.reenable()
        case .keyDown:
            engine.handle(event)
        default:
            break
        }
    }
    return Unmanaged.passUnretained(event)
}

extension Array {
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0 else { return [self] }
        return stride(from: 0, to: count, by: size).map {
            Array(self[$0..<Swift.min($0 + size, count)])
        }
    }
}
