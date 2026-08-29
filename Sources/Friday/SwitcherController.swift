import AppKit
import SwiftUI
import Carbon.HIToolbox
import FridayCore

/// The ⌥Tab window switcher.
///
/// Behaves the way ⌘Tab does: hold the modifier, tap Tab to move through the
/// list, release to commit. ⌘Tab itself cannot be claimed — macOS reserves it —
/// so Friday uses ⌥Tab and watches for Option being released.
@MainActor
final class SwitcherController {
    private var panel: NSPanel?
    private var hosting: NSHostingView<SwitcherView>?
    private var flagsMonitor: Any?
    private var keyMonitor: Any?

    private let switcher = WindowSwitcher()
    private var windows: [SwitchableWindow] = []
    private var selection = 0

    var isVisible: Bool { panel?.isVisible ?? false }

    /// Invoked by the hotkey: opens the switcher, or advances it if already open.
    func advance(by step: Int = 1) {
        if isVisible {
            guard !windows.isEmpty else { return }
            selection = (selection + step + windows.count) % windows.count
            render()
            return
        }

        windows = switcher.windows()
        guard windows.count > 1 else { return }
        // Start on the window behind the current one, like ⌘Tab does.
        selection = min(1, windows.count - 1)
        show()
    }

    // MARK: Panel

    private func show() {
        let view = SwitcherView(
            windows: windows,
            selection: selection,
            iconProvider: { [switcher] in switcher.icon(for: $0) }
        )
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(origin: .zero, size: hosting.fittingSize)

        let panel = NSPanel(
            contentRect: hosting.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.contentView = hosting
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .modalPanel
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.ignoresMouseEvents = false
        panel.hidesOnDeactivate = false

        centre(panel)
        panel.orderFrontRegardless()

        self.panel = panel
        self.hosting = hosting
        startMonitoring()
    }

    private func centre(_ panel: NSPanel) {
        // The screen with the pointer is the one the user is looking at.
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) }
            ?? NSScreen.main
            ?? NSScreen.screens[0]

        let frame = screen.visibleFrame
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(
            x: frame.midX - size.width / 2,
            y: frame.midY - size.height / 2
        ))
    }

    private func render() {
        guard let hosting else { return }
        hosting.rootView = SwitcherView(
            windows: windows,
            selection: selection,
            iconProvider: { [switcher] in switcher.icon(for: $0) }
        )
    }

    // MARK: Monitoring

    private func startMonitoring() {
        // Option released means "commit", which is what makes this feel like ⌘Tab.
        flagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, self.isVisible else { return }
                if !event.modifierFlags.contains(.option) { self.commit() }
            }
        }

        keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, self.isVisible else { return }
                switch Int(event.keyCode) {
                case kVK_Escape:
                    self.dismiss()
                case kVK_LeftArrow:
                    self.advance(by: -1)
                case kVK_RightArrow:
                    self.advance(by: 1)
                default:
                    break
                }
            }
        }
    }

    private func stopMonitoring() {
        if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor) }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        flagsMonitor = nil
        keyMonitor = nil
    }

    private func commit() {
        let target = windows.indices.contains(selection) ? windows[selection] : nil
        dismiss()
        if let target { switcher.activate(target) }
    }

    func dismiss() {
        stopMonitoring()
        panel?.orderOut(nil)
        panel = nil
        hosting = nil
        windows = []
        selection = 0
    }
}

// MARK: - View

struct SwitcherView: View {
    let windows: [SwitchableWindow]
    let selection: Int
    let iconProvider: (SwitchableWindow) -> NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(windows.enumerated()), id: \.element.id) { index, window in
                row(window, isSelected: index == selection)
            }
        }
        .padding(8)
        .frame(width: 420)
        .background(background)
    }

    private var background: some View {
        RoundedRectangle(cornerRadius: 12)
            .fill(.regularMaterial)
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
            )
    }

    private func row(_ window: SwitchableWindow, isSelected: Bool) -> some View {
        HStack(spacing: 9) {
            icon(for: window)
            VStack(alignment: .leading, spacing: 1) {
                Text(window.displayTitle)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
                Text(window.appName)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(isSelected ? Color.accentColor.opacity(0.22) : Color.clear)
        )
    }

    @ViewBuilder
    private func icon(for window: SwitchableWindow) -> some View {
        if let image = iconProvider(window) {
            Image(nsImage: image)
                .resizable()
                .frame(width: 26, height: 26)
        } else {
            Image(systemName: "macwindow")
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
                .frame(width: 26, height: 26)
        }
    }
}
