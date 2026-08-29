import SwiftUI
import UniformTypeIdentifiers
import FridayCore

struct DiskSection: View {
    @ObservedObject var cleaner: Cleaner
    @ObservedObject var uninstaller: Uninstaller

    var body: some View {
        VStack(spacing: 8) {
            UninstallCard(uninstaller: uninstaller)
            CleanerCard(cleaner: cleaner)
        }
    }
}

// MARK: - Uninstaller

private struct UninstallCard: View {
    @ObservedObject var uninstaller: Uninstaller
    @State private var targeted = false

    var body: some View {
        Card {
            SectionHeader(title: "Uninstall an app", trailing: trailing)
            if uninstaller.appName == nil {
                dropZone
            } else {
                inspection
            }
            if let result = uninstaller.lastResult {
                Text(result)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var trailing: String? {
        guard uninstaller.totalSelectedSize > 0 else { return nil }
        return Format.bytes(uninstaller.totalSelectedSize)
    }

    private var dropZone: some View {
        VStack(spacing: 3) {
            Image(systemName: "arrow.down.app")
                .font(.system(size: 16))
                .foregroundStyle(.tertiary)
            Text("Drop an app here")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Text("Its caches, preferences and containers go too.")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(dropBackground)
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            uninstaller.inspect(url)
            return true
        } isTargeted: { targeted = $0 }
    }

    private var dropBackground: some View {
        RoundedRectangle(cornerRadius: 8)
            .strokeBorder(
                targeted ? Color.accentColor : Color.primary.opacity(0.15),
                style: StrokeStyle(lineWidth: 1, dash: [4, 3])
            )
    }

    @ViewBuilder
    private var inspection: some View {
        if uninstaller.isWorking {
            Text("Looking for related files…")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(uninstaller.candidates) { candidate in
                    CandidateRow(candidate: candidate, uninstaller: uninstaller)
                }
            }
            HStack {
                Button("Cancel") { uninstaller.reset() }
                    .buttonStyle(.plain)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Move to Trash") { uninstaller.uninstall() }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.accentColor)
            }
        }
    }
}

private struct CandidateRow: View {
    let candidate: UninstallCandidate
    @ObservedObject var uninstaller: Uninstaller

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: candidate.isSelected ? "checkmark.square.fill" : "square")
                .font(.system(size: 10))
                .foregroundStyle(candidate.isSelected ? Color.accentColor : Color.secondary.opacity(0.5))
            VStack(alignment: .leading, spacing: 0) {
                Text(candidate.name)
                    .font(.system(size: 10, weight: candidate.isApplication ? .semibold : .regular))
                    .lineLimit(1)
                Text(candidate.location)
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Text(Format.bytes(candidate.size))
                .font(.system(size: 9))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .onTapGesture { uninstaller.toggle(candidate) }
    }
}

// MARK: - Cleaner

private struct CleanerCard: View {
    @ObservedObject var cleaner: Cleaner

    var body: some View {
        Card {
            SectionHeader(title: "Reclaim space", trailing: trailing)
            if cleaner.isScanning {
                Text(cleaner.progress)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            } else if cleaner.categories.isEmpty {
                idle
            } else {
                results
            }
            if let reclaimed = cleaner.lastReclaimed {
                Text("Moved \(Format.bytes(reclaimed)) to Trash.")
                    .font(.system(size: 10))
                    .foregroundStyle(.green)
            }
        }
    }

    private var trailing: String? {
        cleaner.totalFound > 0 ? Format.bytes(cleaner.totalFound) + " found" : nil
    }

    private var idle: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Caches, logs and leftovers from apps you removed.")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Scan") { cleaner.scan() }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.accentColor)
        }
    }

    private var results: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(cleaner.categories) { category in
                CategoryBlock(category: category, cleaner: cleaner)
            }
            HStack {
                Text("\(Format.bytes(cleaner.totalSelected)) selected")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Move to Trash") { cleaner.clean() }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(cleaner.totalSelected > 0 ? Color.accentColor : .secondary)
                    .disabled(cleaner.totalSelected == 0)
            }
        }
    }
}

private struct CategoryBlock: View {
    let category: CleanupCategory
    @ObservedObject var cleaner: Cleaner
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            header
            if expanded {
                ForEach(category.items) { item in
                    itemRow(item)
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 5) {
            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                .font(.system(size: 8))
                .foregroundStyle(.tertiary)
            Text(category.title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(category.isSafeByDefault ? Color.primary : Color.orange)
            Spacer()
            Text(Format.bytes(category.totalSize))
                .font(.system(size: 10))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .onTapGesture { expanded.toggle() }
    }

    private func itemRow(_ item: CleanupItem) -> some View {
        HStack(spacing: 6) {
            Image(systemName: item.isSelected ? "checkmark.square.fill" : "square")
                .font(.system(size: 9))
                .foregroundStyle(item.isSelected ? Color.accentColor : Color.secondary.opacity(0.5))
            Text(item.name)
                .font(.system(size: 10))
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(Format.bytes(item.size))
                .font(.system(size: 9))
                .monospacedDigit()
                .foregroundStyle(.tertiary)
        }
        .padding(.leading, 13)
        .contentShape(Rectangle())
        .onTapGesture { cleaner.toggle(item, in: category) }
    }
}
