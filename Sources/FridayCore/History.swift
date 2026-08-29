import Foundation

/// A fixed-size ring of recent values, for sparklines.
///
/// Sized in samples rather than seconds because the sampling interval changes
/// with power state — see `Scheduler`.
public struct History: Sendable {
    private var storage: [Double]
    private var cursor = 0
    private var filled = 0
    public let capacity: Int

    public init(capacity: Int = 60) {
        self.capacity = max(capacity, 1)
        self.storage = Array(repeating: 0, count: self.capacity)
    }

    public mutating func append(_ value: Double) {
        storage[cursor] = value
        cursor = (cursor + 1) % capacity
        filled = min(filled + 1, capacity)
    }

    /// Oldest to newest.
    public var values: [Double] {
        guard filled > 0 else { return [] }
        if filled < capacity { return Array(storage[0..<filled]) }
        return Array(storage[cursor...] + storage[..<cursor])
    }

    public var latest: Double? { filled > 0 ? storage[(cursor + capacity - 1) % capacity] : nil }
    public var peak: Double { values.max() ?? 0 }
    public var isEmpty: Bool { filled == 0 }
}
