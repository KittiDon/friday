import AppKit
import SwiftUI
import Combine
import Carbon.HIToolbox
import FridayCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var store: VitalsStore!
    private var cancellables = Set<AnyCancellable>()
    private var outsideClickMonitor: Any?
    private let windows = WindowManager()
    private var clipboard: ClipboardHistory!
    private let cleaner = Cleaner()
    private let uninstaller = Uninstaller()
    private let snippets = SnippetEngine()
    private let capture = ScreenCapture()
    private let mixer = AudioMixer()
    private let switcherController = SwitcherController()
    private let keepAwake = KeepAwake()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let store = VitalsStore()
        self.store = store

        let clipboard = ClipboardHistory()
        clipboard.start()
        self.clipboard = clipboard

        buildStatusItem()
        buildPopover(store: store)

        // Redraw the menu bar readout whenever the numbers change.
        store.$vitals
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.updateReadout() }
            }
            .store(in: &cancellables)

        registerWindowShortcuts()
        // Silently a no-op without Accessibility; the panel explains why.
        snippets.start()
        registerSwitcherShortcut()
        registerPastePlainShortcut()
        updateReadout()
        FileHandle.standardError.write(Data("Friday: ready\n".utf8))
    }

    func applicationWillTerminate(_ notification: Notification) {
        mixer.unmuteAll()
        snippets.stop()
        keepAwake.stop()
        switcherController.dismiss()
        if let monitor = outsideClickMonitor { NSEvent.removeMonitor(monitor) }
    }

    // MARK: Window shortcuts

    /// Carbon hotkeys can be claimed without any permission; only acting on a
    /// window needs Accessibility. Registering up front means the shortcuts
    /// start working the moment the user grants it, with no restart.
    private func registerWindowShortcuts() {
        var taken: [String] = []
        for binding in WindowShortcuts.defaults {
            let slot = binding.slot
            let claimed = HotKeyManager.shared.register(binding.shortcut) { [weak self] in
                self?.windows.apply(slot)
            }
            if !claimed { taken.append(binding.shortcut.display) }
        }
        if !taken.isEmpty {
            let message = "Friday: shortcuts already in use elsewhere: \(taken.joined(separator: " "))\n"
            FileHandle.standardError.write(Data(message.utf8))
        }
    }

    /// Option-Tab, because macOS reserves Command-Tab and will not hand it over.
    private func registerSwitcherShortcut() {
        let shortcut = Shortcut(
            keyCode: UInt32(kVK_Tab),
            modifiers: UInt32(optionKey),
            display: "⌥⇥"
        )
        let claimed = HotKeyManager.shared.register(shortcut) { [weak self] in
            self?.switcherController.advance()
        }
        if !claimed {
            FileHandle.standardError.write(Data("Friday: ⌥Tab is already taken\n".utf8))
        }
    }

    /// ⌥⌘V pastes without formatting, leaving the rich original on the clipboard.
    private func registerPastePlainShortcut() {
        let shortcut = Shortcut(
            keyCode: UInt32(kVK_ANSI_V),
            modifiers: UInt32(optionKey | cmdKey),
            display: "⌥⌘V"
        )
        HotKeyManager.shared.register(shortcut) {
            PastePlain.paste()
        }
    }

    // MARK: Status item

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = statusItem.button else { return }
        button.target = self
        button.action = #selector(statusItemClicked)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    /// Draws the compact readout: CPU load, then temperature tinted by how hot it is.
    private func updateReadout() {
        guard let button = statusItem?.button, let store else { return }

        let text = NSMutableAttributedString()
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)

        if let busy = store.vitals.cpu?.total.busy {
            text.append(NSAttributedString(
                string: String(format: "%.0f%%", busy * 100),
                attributes: [.font: font, .foregroundColor: NSColor.labelColor]
            ))
        }

        if let temperature = store.vitals.cpuTemperature {
            if text.length > 0 {
                text.append(NSAttributedString(string: "  ", attributes: [.font: font]))
            }
            text.append(NSAttributedString(
                string: String(format: "%.0f°", temperature),
                attributes: [.font: font, .foregroundColor: readoutColor(store.thermalStatus)]
            ))
        }

        if text.length == 0 {
            text.append(NSAttributedString(string: "Friday", attributes: [.font: font]))
        }
        button.attributedTitle = text
    }

    /// Stay neutral until the machine is actually warm — a permanently coloured
    /// menu bar item is noise, not information.
    private func readoutColor(_ status: ThermalStatus) -> NSColor {
        switch status {
        case .cool, .warm: return .labelColor
        case .hot: return .systemOrange
        case .critical: return .systemRed
        }
    }

    // MARK: Panel

    private func buildPopover(store: VitalsStore) {
        let panel = VitalsPanel(
            store: store,
            clipboard: clipboard,
            cleaner: cleaner,
            uninstaller: uninstaller,
            snippets: snippets,
            capture: capture,
            mixer: mixer,
            keepAwake: keepAwake
        ) { NSApp.terminate(nil) }
        popover = NSPopover()
        popover.contentViewController = NSHostingController(rootView: panel)
        popover.behavior = .transient
        popover.animates = false
    }

    @objc private func statusItemClicked() {
        guard let event = NSApp.currentEvent else { return }
        if event.type == .rightMouseUp {
            showContextMenu()
        } else {
            togglePanel()
        }
    }

    private func togglePanel() {
        popover.isShown ? closePanel() : openPanel()
    }

    private func openPanel() {
        guard let button = statusItem.button else { return }
        mixer.refresh()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        // Sampling speeds up only while someone is actually reading the numbers.
        store.setPanelOpen(true)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func closePanel() {
        popover.performClose(nil)
        store.setPanelOpen(false)
    }

    private func showContextMenu() {
        let menu = NSMenu()
        menu.addItem(withTitle: "Friday", action: nil, keyEquivalent: "")
        menu.addItem(.separator())
        let quit = NSMenuItem(
            title: "Quit Friday",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        menu.addItem(quit)

        // Attaching the menu permanently would steal the left click, so it is
        // set, popped, and immediately detached.
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }
}
