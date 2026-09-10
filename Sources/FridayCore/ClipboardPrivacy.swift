import Foundation
import AppKit
import Combine

/// Clipboard hygiene: emptying it after a while, and on sleep or lock.
///
/// This clears the *system* clipboard only. Friday's own history is untouched,
/// so nothing you meant to keep is lost — the point is that a password or token
/// sitting on the pasteboard indefinitely is a liability.
@MainActor
public final class ClipboardPrivacy: ObservableObject {
    @Published public var autoClearEnabled: Bool {
        didSet {
            UserDefaults.standard.set(autoClearEnabled, forKey: "clipboardAutoClear")
            reschedule()
        }
    }

    @Published public var autoClearDelay: TimeInterval {
        didSet {
            UserDefaults.standard.set(autoClearDelay, forKey: "clipboardAutoClearDelay")
            reschedule()
        }
    }

    @Published public var clearOnLock: Bool {
        didSet { UserDefaults.standard.set(clearOnLock, forKey: "clipboardClearOnLock") }
    }

    @Published public var cleanURLsAutomatically: Bool {
        didSet { UserDefaults.standard.set(cleanURLsAutomatically, forKey: "cleanURLsAutomatically") }
    }

    @Published public private(set) var lastCleaned: String?

    private var clearTimer: Timer?
    private var lastChangeCount: Int

    public static let delayOptions: [(label: String, seconds: TimeInterval)] = [
        ("30 seconds", 30), ("1 minute", 60), ("5 minutes", 300), ("15 minutes", 900)
    ]

    public init() {
        let defaults = UserDefaults.standard
        autoClearEnabled = defaults.object(forKey: "clipboardAutoClear") as? Bool ?? false
        autoClearDelay = defaults.object(forKey: "clipboardAutoClearDelay") as? Double ?? 300
        clearOnLock = defaults.object(forKey: "clipboardClearOnLock") as? Bool ?? false
        cleanURLsAutomatically = defaults.object(forKey: "cleanURLsAutomatically") as? Bool ?? false
        lastChangeCount = NSPasteboard.general.changeCount
        observeLock()
    }

    deinit { clearTimer?.invalidate() }

    /// Called by the clipboard watcher whenever something new is copied.
    public func noteCopy() {
        lastChangeCount = NSPasteboard.general.changeCount
        if cleanURLsAutomatically { cleanIfURL() }
        reschedule()
    }

    // MARK: Auto clear

    private func reschedule() {
        clearTimer?.invalidate()
        clearTimer = nil
        guard autoClearEnabled else { return }

        clearTimer = Timer.scheduledTimer(withTimeInterval: autoClearDelay, repeats: false) { _ in
            Task { @MainActor [weak self] in self?.clearIfUnchanged() }
        }
    }

    /// Only clears if nothing new was copied since the timer was set —
    /// otherwise a fresh copy would be wiped by an old countdown.
    private func clearIfUnchanged() {
        guard NSPasteboard.general.changeCount == lastChangeCount else { return }
        NSPasteboard.general.clearContents()
        lastChangeCount = NSPasteboard.general.changeCount
    }

    private func observeLock() {
        let centre = DistributedNotificationCenter.default()
        centre.addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"),
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.clearOnLock else { return }
                NSPasteboard.general.clearContents()
            }
        }
    }

    // MARK: Clean URL

    /// Strips tracking parameters from a copied link, in place.
    @discardableResult
    public func cleanIfURL() -> Bool {
        let pasteboard = NSPasteboard.general
        guard let text = pasteboard.string(forType: .string),
              let cleaned = CleanURL.clean(text) else { return false }

        pasteboard.clearContents()
        pasteboard.setString(cleaned, forType: .string)
        lastChangeCount = pasteboard.changeCount
        lastCleaned = cleaned
        return true
    }

    /// How many trackers are sitting on the clipboard right now.
    public var pendingTrackerCount: Int {
        guard let text = NSPasteboard.general.string(forType: .string) else { return 0 }
        return CleanURL.trackerCount(in: text)
    }
}
