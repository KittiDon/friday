import SwiftUI
import FridayCore

struct SnippetsSection: View {
    @ObservedObject var snippets: SnippetEngine
    let accessibilityTrusted: Bool

    @State private var isAdding = false
    @State private var newTrigger = ""
    @State private var newExpansion = ""

    var body: some View {
        Card {
            SectionHeader(title: "Snippets", trailing: statusLabel)
            if !accessibilityTrusted {
                permissionNote
            }
            list
            if isAdding { addForm } else { addButton }
        }
    }

    private var statusLabel: String? {
        snippets.isRunning ? "active" : "off"
    }

    private var permissionNote: some View {
        Text("Needs Accessibility to watch for triggers. Grant it in the Windows tab.")
            .font(.system(size: 10))
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var list: some View {
        VStack(spacing: 3) {
            ForEach(snippets.snippets) { snippet in
                SnippetRow(snippet: snippet, engine: snippets)
            }
        }
    }

    private var addButton: some View {
        Button("Add snippet") { isAdding = true }
            .buttonStyle(.plain)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(Color.accentColor)
    }

    private var addForm: some View {
        VStack(alignment: .leading, spacing: 5) {
            TextField("Trigger, e.g. ;email", text: $newTrigger)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11))
            TextField("Expands to…", text: $newExpansion, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11))
                .lineLimit(1...4)
            Text("Placeholders: {date}, {time}, {clipboard}")
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
            HStack {
                Button("Cancel") { reset() }
                    .buttonStyle(.plain)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Save", action: save)
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(canSave ? Color.accentColor : .secondary)
                    .disabled(!canSave)
            }
        }
    }

    private var canSave: Bool {
        !newTrigger.trimmingCharacters(in: .whitespaces).isEmpty
            && !newExpansion.isEmpty
    }

    private func save() {
        guard canSave else { return }
        snippets.add(Snippet(
            trigger: newTrigger.trimmingCharacters(in: .whitespaces),
            expansion: newExpansion
        ))
        reset()
    }

    private func reset() {
        isAdding = false
        newTrigger = ""
        newExpansion = ""
    }
}

private struct SnippetRow: View {
    let snippet: Snippet
    @ObservedObject var engine: SnippetEngine
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 7) {
            Text(snippet.trigger)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(snippet.isEnabled ? Color.accentColor : Color.secondary)
            Text(snippet.preview)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            if hovering {
                Button { engine.remove(snippet) } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.plain)
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(
            Color.primary.opacity(hovering ? 0.07 : 0.03),
            in: RoundedRectangle(cornerRadius: 5)
        )
        .contentShape(Rectangle())
        .onTapGesture { engine.toggle(snippet) }
        .onHover { hovering = $0 }
        .opacity(snippet.isEnabled ? 1 : 0.5)
    }
}
