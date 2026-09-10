import Foundation

public struct DiskSample: Sendable {
    public let total: UInt64
    public let available: UInt64

    public init(total: UInt64, available: UInt64) {
        self.total = total
        self.available = available
    }

    public var used: UInt64 { total > available ? total - available : 0 }

    public var usedFraction: Double {
        guard total > 0 else { return 0 }
        return min(Double(used) / Double(total), 1)
    }

    /// Below this, macOS starts misbehaving well before the disk is actually full.
    public var isLow: Bool { available < 10_000_000_000 }
}

public final class DiskSampler {
    private let url: URL

    public init(path: String = "/") {
        self.url = URL(fileURLWithPath: path)
    }

    public func sample() -> DiskSample? {
        // `forImportantUsage` reports what the system would actually free up for
        // you, including purgeable space — the figure Finder shows.
        let keys: Set<URLResourceKey> = [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ]
        guard let values = try? url.resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity else { return nil }

        let available = values.volumeAvailableCapacityForImportantUsage
            .map { UInt64($0) } ?? UInt64(values.volumeAvailableCapacity ?? 0)

        return DiskSample(total: UInt64(total), available: available)
    }
}
