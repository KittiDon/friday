import SwiftUI
import FridayCore

struct ToolsSection: View {
    @ObservedObject var keepAwake: KeepAwake
    @State private var duration: KeepAwake.Duration = .indefinite

    var body: some View {
        Card {
            SectionHeader(title: "Quick tools", trailing: awakeStatus)
            awakeRow
            Divider().padding(.vertical, 1)
            toggles
        }
    }

    // MARK: Keep awake

    private var awakeStatus: String? {
        guard keepAwake.isActive else { return nil }
        guard let remaining = keepAwake.remaining else { return "on" }
        return Format.duration(remaining) + " left"
    }

    private var awakeRow: some View {
        HStack(spacing: 7) {
            Button { keepAwake.toggle(duration) } label: {
                HStack(spacing: 5) {
                    Image(systemName: keepAwake.isActive ? "cup.and.saucer.fill" : "cup.and.saucer")
                        .font(.system(size: 11))
                    Text(keepAwake.isActive ? "Staying awake" : "Keep awake")
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(keepAwake.isActive ? Color.accentColor : Color.primary)
            }
            .buttonStyle(.plain)

            Spacer(minLength: 4)

            Picker("", selection: $duration) {
                ForEach(KeepAwake.Duration.allCases) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .controlSize(.mini)
            .frame(width: 96)
            .disabled(keepAwake.isActive)
        }
    }

    // MARK: Toggles

    private var toggles: some View {
        // Columns follow the number of toggles, so the row is always even.
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: QuickToggles.all.count), spacing: 5) {
            ForEach(QuickToggles.all) { toggle in
                Button { toggle.action() } label: {
                    VStack(spacing: 3) {
                        Image(systemName: toggle.symbol)
                            .font(.system(size: 12))
                        Text(toggle.title)
                            .font(.system(size: 8))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
            }
        }
    }
}
