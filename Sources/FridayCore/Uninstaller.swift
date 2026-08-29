import Foundation
import AppKit
import Combine

public struct UninstallCandidate: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let location: String
    public let url: URL
    public let size: UInt64
    /// True for the application bundle itself, as opposed to a support file.
    public let isApplication: Bool
    public var isSelected: Bool
}

/// Removes an app together with the files it scattered around the Library.
///
/// Related files start unselected. Matching by bundle identifier is reliable;
/// matching by app name is a guess, and guesses should not be pre-approved.
@MainActor
public final class Uninstaller: ObservableObject {
    @Published public private(set) var appName: String?
    @Published public private(set) var bundleID: String?
    @Published public private(set) var candidates: [UninstallCandidate] = []
    @Published public private(set) var isWorking = false
    @Published public private(set) var lastResult: String?

    public init() {}

    public var totalSelectedSize: UInt64 {
        candidates.filter(\.isSelected).reduce(0) { $0 + $1.size }
    }

    public func reset() {
        appName = nil
        bundleID = nil
        candidates = []
        lastResult = nil
    }

    /// Inspects an app bundle and lists everything belonging to it.
    public func inspect(_ appURL: URL) {
        guard appURL.pathExtension == "app",
              let bundle = Bundle(url: appURL) else {
            lastResult = "That is not an application."
            return
        }

        let identifier = bundle.bundleIdentifier
        let name = appURL.deletingPathExtension().lastPathComponent

        appName = name
        bundleID = identifier
        isWorking = true
        lastResult = nil

        Task.detached(priority: .utility) { [weak self] in
            let found = Self.findRelated(appURL: appURL, bundleID: identifier, name: name)
            guard let self else { return }
            await MainActor.run {
                self.candidates = found
                self.isWorking = false
            }
        }
    }

    private nonisolated static func findRelated(
        appURL: URL,
        bundleID: String?,
        name: String
    ) -> [UninstallCandidate] {
        var results: [UninstallCandidate] = []

        // The bundle itself is always selected — it is what was asked for.
        results.append(UninstallCandidate(
            id: appURL.path,
            name: appURL.lastPathComponent,
            location: appURL.deletingLastPathComponent().path,
            url: appURL,
            size: DiskScanner.size(of: appURL),
            isApplication: true,
            isSelected: true
        ))

        // Exact bundle-identifier matches: these are unambiguous.
        if let bundleID {
            let exactPaths: [URL] = [
                DiskScanner.library("Application Support", bundleID),
                DiskScanner.library("Caches", bundleID),
                DiskScanner.library("Preferences", "\(bundleID).plist"),
                DiskScanner.library("Containers", bundleID),
                DiskScanner.library("HTTPStorages", bundleID),
                DiskScanner.library("WebKit", bundleID),
                DiskScanner.library("Saved Application State", "\(bundleID).savedState"),
                DiskScanner.library("Logs", bundleID)
            ]
            for path in exactPaths {
                guard let candidate = make(path, selected: true) else { continue }
                results.append(candidate)
            }

            // Group containers and launch agents embed the ID rather than equal it.
            results.append(contentsOf: matches(
                in: DiskScanner.library("Group Containers"),
                containing: bundleID,
                selected: true
            ))
            results.append(contentsOf: matches(
                in: DiskScanner.library("LaunchAgents"),
                containing: bundleID,
                selected: true
            ))
        }

        // Name matches are inference, so they are never pre-selected.
        for parent in [DiskScanner.library("Application Support"), DiskScanner.library("Caches")] {
            for candidate in matches(in: parent, containing: name, selected: false) {
                guard !results.contains(where: { $0.id == candidate.id }) else { continue }
                results.append(candidate)
            }
        }

        return results.sorted { $0.size > $1.size }
    }

    private nonisolated static func make(_ url: URL, selected: Bool) -> UninstallCandidate? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return UninstallCandidate(
            id: url.path,
            name: url.lastPathComponent,
            location: url.deletingLastPathComponent()
                .path.replacingOccurrences(of: DiskScanner.home.path, with: "~"),
            url: url,
            size: DiskScanner.size(of: url),
            isApplication: false,
            isSelected: selected
        )
    }

    private nonisolated static func matches(
        in parent: URL,
        containing needle: String,
        selected: Bool
    ) -> [UninstallCandidate] {
        let children = (try? FileManager.default.contentsOfDirectory(
            at: parent,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []

        return children
            .filter { $0.lastPathComponent.localizedCaseInsensitiveContains(needle) }
            .compactMap { make($0, selected: selected) }
    }

    public func toggle(_ candidate: UninstallCandidate) {
        guard let index = candidates.firstIndex(where: { $0.id == candidate.id }) else { return }
        candidates[index].isSelected.toggle()
    }

    /// Moves everything selected to the Trash.
    public func uninstall() {
        let selected = candidates.filter(\.isSelected)
        guard !selected.isEmpty else { return }

        // Refuse to act on a running app: its files would be recreated on quit.
        if let bundleID, NSRunningApplication
            .runningApplications(withBundleIdentifier: bundleID).isEmpty == false {
            lastResult = "\(appName ?? "That app") is running. Quit it first."
            return
        }

        isWorking = true
        Task.detached(priority: .utility) { [weak self] in
            var removed = 0
            var reclaimed: UInt64 = 0
            for candidate in selected where DiskScanner.moveToTrash(candidate.url) {
                removed += 1
                reclaimed += candidate.size
            }
            let summary = ByteCountFormatter.string(fromByteCount: Int64(reclaimed), countStyle: .file)
            guard let self else { return }
            await MainActor.run {
                self.lastResult = "Moved \(removed) item\(removed == 1 ? "" : "s") to Trash — \(summary)."
                self.candidates = []
                self.appName = nil
                self.bundleID = nil
                self.isWorking = false
            }
        }
    }
}
