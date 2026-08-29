import Foundation

/// Shared file-size and path helpers for the cleaner and the uninstaller.
public enum DiskScanner {
    /// Total allocated size of a file or directory tree.
    ///
    /// Uses allocated size rather than logical size, so the number matches what
    /// the disk actually gets back.
    public static func size(of url: URL) -> UInt64 {
        let manager = FileManager.default
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return 0 }

        if !isDirectory.boolValue {
            let values = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey])
            return UInt64(values?.totalFileAllocatedSize ?? values?.fileAllocatedSize ?? 0)
        }

        guard let enumerator = manager.enumerator(
            at: url,
            includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles],
            errorHandler: { _, _ in true }   // an unreadable subfolder should not abort the scan
        ) else { return 0 }

        var total: UInt64 = 0
        for case let item as URL in enumerator {
            let values = try? item.resourceValues(
                forKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isRegularFileKey]
            )
            guard values?.isRegularFile == true else { continue }
            total += UInt64(values?.totalFileAllocatedSize ?? values?.fileAllocatedSize ?? 0)
        }
        return total
    }

    public static var home: URL {
        FileManager.default.homeDirectoryForCurrentUser
    }

    public static func library(_ components: String...) -> URL {
        components.reduce(home.appendingPathComponent("Library")) {
            $0.appendingPathComponent($1)
        }
    }

    /// Moves to Trash. Friday never deletes anything outright, so every action
    /// here is recoverable from Finder.
    @discardableResult
    public static func moveToTrash(_ url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            return true
        } catch {
            return false
        }
    }

    /// Bundle identifiers of everything currently installed.
    ///
    /// Used to tell genuine leftovers from the support files of apps that are
    /// still present.
    public static func installedBundleIDs() -> Set<String> {
        var ids: Set<String> = []
        let roots = [
            URL(fileURLWithPath: "/Applications"),
            URL(fileURLWithPath: "/System/Applications"),
            home.appendingPathComponent("Applications")
        ]

        for root in roots {
            let contents = (try? FileManager.default.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )) ?? []

            for item in contents where item.pathExtension == "app" {
                guard let bundle = Bundle(url: item), let id = bundle.bundleIdentifier else { continue }
                ids.insert(id)
            }
        }
        return ids
    }
}
