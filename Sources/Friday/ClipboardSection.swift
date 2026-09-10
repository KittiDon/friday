import SwiftUI
import FridayCore

struct ClipboardSection: View {
    @ObservedObject var clipboard: ClipboardHistory
    @ObservedObject var privacy: ClipboardPrivacy
    @State private var query = ""

    var body: some View {
        VStack(spacing: 8) {
            privacyCard
            searchField
            if filtered.isEmpty {
                empty
            } else {
                list
            }
        }
    }

    private var privacyCard: some View {
        Card {
            SectionHeader(title: "Clipboard privacy", trailing: trackerBadge)
            Toggle(isOn: $privacy.cleanURLsAutomatically) {
                Text("Strip tracking from copied links").font(.system(size: 11))
            }
            .toggleStyle(.switch)
            .controlSize(.mini)

            Toggle(isOn: $privacy.autoClearEnabled) {
                Text("Empty clipboard after a while").font(.system(size: 11))
            }
            .toggleStyle(.switch)
            .controlSize(.mini)

            if privacy.autoClearEnabled { delayPicker }

            Toggle(isOn: $privacy.clearOnLock) {
                Text("Empty when the screen locks").font(.system(size: 11))
            }
            .toggleStyle(.switch)
            .controlSize(.mini)

            Text("Clears the system clipboard only — your history here is kept. ⌥⌘V pastes without formatting.")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var delayPicker: some View {
        Picker("", selection: $privacy.autoClearDelay) {
            ForEach(ClipboardPrivacy.delayOptions, id: \.seconds) { option in
                Text(option.label).tag(option.seconds)
            }
        }
        .labelsHidden()
        .controlSize(.mini)
        .padding(.leading, 12)
    }

    private var trackerBadge: String? {
        let count = privacy.pendingTrackerCount
        return count > 0 ? "\(count) tracker\(count == 1 ? "" : "s") on clipboard" : nil
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
            TextField("Search", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 11))
            if !clipboard.entries.isEmpty {
                Button("Clear") { clipboard.clear() }
                    .buttonStyle(.plain)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
    }

    private var list: some View {
        VStack(spacing: 3) {
            ForEach(filtered) { entry in
                ClipboardRow(entry: entry, clipboard: clipboard)
            }
        }
    }

    private var empty: some View {
        VStack(spacing: 4) {
            Text(clipboard.entries.isEmpty ? "Nothing copied yet" : "No matches")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            if clipboard.entries.isEmpty {
                Text("Anything you copy shows up here. Password manager entries are skipped.")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
    }

    private var filtered: [ClipboardEntry] {
        let sorted = clipboard.entries.sorted { left, right in
            left.isPinned == right.isPinned ? left.date > right.date : left.isPinned
        }
        guard !query.isEmpty else { return sorted }
        return sorted.filter { $0.preview.localizedCaseInsensitiveContains(query) }
    }
}

/// One clipboard entry. Click to put it back on the clipboard.
private struct ClipboardRow: View {
    let entry: ClipboardEntry
    @ObservedObject var clipboard: ClipboardHistory
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 7) {
            icon
            Text(entry.preview)
                .font(.system(size: 11))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            if hovering { actions } else if entry.isPinned { pinMark }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(background, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onTapGesture { clipboard.restore(entry) }
        .onHover { hovering = $0 }
    }

    private var icon: some View {
        Image(systemName: symbolName)
            .font(.system(size: 10))
            .foregroundStyle(.tertiary)
            .frame(width: 12)
    }

    private var symbolName: String {
        switch entry.kind {
        case .text: return "text.alignleft"
        case .fileURLs: return "doc"
        case .image: return "photo"
        }
    }

    private var pinMark: some View {
        Image(systemName: "pin.fill")
            .font(.system(size: 8))
            .foregroundStyle(.tertiary)
    }

    private var actions: some View {
        HStack(spacing: 8) {
            Button { clipboard.togglePin(entry) } label: {
                Image(systemName: entry.isPinned ? "pin.slash" : "pin")
            }
            Button { clipboard.delete(entry) } label: {
                Image(systemName: "xmark")
            }
        }
        .buttonStyle(.plain)
        .font(.system(size: 9))
        .foregroundStyle(.secondary)
    }

    private var background: Color {
        hovering ? Color.primary.opacity(0.07) : Color.primary.opacity(0.03)
    }
}
