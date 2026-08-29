import Foundation
import Combine

public struct CleanupItem: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let url: URL
    public let size: UInt64
    public var isSelected: Bool
}

public struct CleanupCategory: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let detail: String
    /// Leftovers are guesses, so they start unchecked and are reviewed by hand.
    public let isSafeByDefault: Bool
    public var items: [CleanupItem]

    public var totalSize: UInt64 { items.reduce(0) { $0 + $1.size } }
    public var selectedSize: UInt64 { items.filter(\.isSelected).reduce(0) { $0 + $1.size } }
}

/// Finds space that can be reclaimed, and reclaims it to the Trash.
@MainActor
public final class Cleaner: ObservableObject {
    @Published public private(set) var categories: [CleanupCategory] = []
    @Published public private(set) var isScanning = false
    @Published public private(set) var progress = ""
    @Published public private(set) var lastReclaimed: UInt64?

    public init() {}

    public var totalFound: UInt64 { categories.reduce(0) { $0 + $1.totalSize } }
    public var totalSelected: UInt64 { categories.reduce(0) { $0 + $1.selectedSize } }

    // MARK: Scanning

    public func scan() {
        guard !isScanning else { return }
        isScanning = true
        progress = "Scanning…"
        lastReclaimed = nil

        Task.detached(priority: .utility) { [weak self] in
            let found = Self.performScan()
            guard let self else { return }
            await MainActor.run {
                self.categories = found
                self.isScanning = false
                self.progress = ""
            }
        }
    }

    public nonisolated static func performScan() -> [CleanupCategory] {
        var result: [CleanupCategory] = []

        result.append(scanChildren(
            id: "caches",
            title: "Application caches",
            detail: "Rebuilt automatically the next time each app needs them.",
            parent: DiskScanner.library("Caches"),
            safe: true
        ))

        result.append(scanChildren(
            id: "logs",
            title: "Logs",
            detail: "Diagnostic output apps leave behind.",
            parent: DiskScanner.library("Logs"),
            safe: true
        ))

        result.append(scanChildren(
            id: "crash",
            title: "Crash reports",
            detail: "Reports from apps that quit unexpectedly.",
            parent: DiskScanner.library("Application Support", "CrashReporter"),
            safe: true
        ))

        result.append(scanChildren(
            id: "savedstate",
            title: "Saved application state",
            detail: "Window positions apps restore on reopen. Safe to clear.",
            parent: DiskScanner.library("Saved Application State"),
            safe: true
        ))

        result.append(leftovers())

        // Empty categories are noise in the UI.
        return result.filter { !$0.items.isEmpty }
            .map { category in
                var copy = category
                copy.items.sort { $0.size > $1.size }
                return copy
            }
    }

    /// Every direct child of a directory becomes one reviewable item.
    private nonisolated static func scanChildren(
        id: String,
        title: String,
        detail: String,
        parent: URL,
        safe: Bool
    ) -> CleanupCategory {
        let children = (try? FileManager.default.contentsOfDirectory(
            at: parent,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []

        var items: [CleanupItem] = []
        for child in children {
            let size = DiskScanner.size(of: child)
            // Below a megabyte it is not worth showing, let alone deleting.
            guard size > 1_000_000 else { continue }
            items.append(CleanupItem(
                id: child.path,
                name: child.lastPathComponent,
                url: child,
                size: size,
                isSelected: safe
            ))
        }

        return CleanupCategory(
            id: id,
            title: title,
            detail: detail,
            isSafeByDefault: safe,
            items: items
        )
    }

    /// Support folders whose app is no longer installed.
    ///
    /// This is inference, not fact — a folder named like a bundle ID with no
    /// matching app is *probably* an leftover, but plenty of legitimate things
    /// are named that way. So these start unselected.
    private nonisolated static func leftovers() -> CleanupCategory {
        let installed = DiskScanner.installedBundleIDs()
        var items: [CleanupItem] = []

        let roots = [
            DiskScanner.library("Application Support"),
            DiskScanner.library("Containers"),
            DiskScanner.library("HTTPStorages")
        ]

        for root in roots {
            let children = (try? FileManager.default.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )) ?? []

            for child in children {
                let name = child.lastPathComponent
                // Only judge things that actually look like bundle identifiers.
                guard name.contains("."), name.split(separator: ".").count >= 3 else { continue }
                guard !installed.contains(name) else { continue }
                // Apple's own support folders are never candidates.
                guard !name.hasPrefix("com.apple.") else { continue }

                let size = DiskScanner.size(of: child)
                guard size > 5_000_000 else { continue }
                items.append(CleanupItem(
                    id: child.path,
                    name: name,
                    url: child,
                    size: size,
                    isSelected: false
                ))
            }
        }

        return CleanupCategory(
            id: "leftovers",
            title: "Possible leftovers",
            detail: "Support folders with no matching app installed. Unchecked — review before removing.",
            isSafeByDefault: false,
            items: items
        )
    }

    // MARK: Selection

    public func toggle(_ item: CleanupItem, in category: CleanupCategory) {
        guard let categoryIndex = categories.firstIndex(where: { $0.id == category.id }),
              let itemIndex = categories[categoryIndex].items.firstIndex(where: { $0.id == item.id })
        else { return }
        categories[categoryIndex].items[itemIndex].isSelected.toggle()
    }

    public func setAll(_ selected: Bool, in category: CleanupCategory) {
        guard let index = categories.firstIndex(where: { $0.id == category.id }) else { return }
        for itemIndex in categories[index].items.indices {
            categories[index].items[itemIndex].isSelected = selected
        }
    }

    // MARK: Cleaning

    /// Moves everything selected to the Trash. Nothing is deleted outright, so
    /// a mistake costs a trip to Finder rather than the file.
    public func clean() {
        let selected = categories.flatMap { $0.items }.filter(\.isSelected)
        guard !selected.isEmpty else { return }

        isScanning = true
        progress = "Moving to Trash…"

        Task.detached(priority: .utility) { [weak self] in
            var reclaimed: UInt64 = 0
            for item in selected where DiskScanner.moveToTrash(item.url) {
                reclaimed += item.size
            }
            guard let self else { return }
            await MainActor.run {
                self.lastReclaimed = reclaimed
                self.isScanning = false
                self.progress = ""
                self.scan()
            }
        }
    }
}
