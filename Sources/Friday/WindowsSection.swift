import SwiftUI
import FridayCore

/// Window snapping shortcuts, and the permission they depend on.
struct WindowsSection: View {
    let store: VitalsStore
    @State private var expanded = false

    var body: some View {
        Card {
            SectionHeader(title: "Window snapping", trailing: expanded ? "hide" : "show all")
                .contentShape(Rectangle())
                .onTapGesture { expanded.toggle() }

            if store.accessibilityTrusted {
                shortcuts
            } else {
                permissionPrompt
            }
        }
    }

    // MARK: Granted

    private var shortcuts: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(visibleBindings, id: \.slot) { binding in
                StatRow(label: binding.slot.title, value: binding.shortcut.display)
            }
            if !expanded {
                Text("\(WindowShortcuts.defaults.count - 4) more — tap the header")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private var visibleBindings: [(slot: WindowSlot, shortcut: Shortcut)] {
        expanded ? WindowShortcuts.defaults : Array(WindowShortcuts.defaults.prefix(4))
    }

    // MARK: Not granted

    private var permissionPrompt: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Needs Accessibility permission")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Text("Moving another app's windows requires it. Nothing else in Friday does.")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("Grant") { store.requestAccessibility() }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                Button("Open Settings") { store.openAccessibilitySettings() }
                    .buttonStyle(.plain)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
    }
}
