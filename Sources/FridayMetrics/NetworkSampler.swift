import Foundation
import Darwin

public struct NetworkSample: Sendable {
    public let downloadBytesPerSecond: Double
    public let uploadBytesPerSecond: Double
    public let totalReceived: UInt64
    public let totalSent: UInt64
}

/// Throughput across all physical interfaces, as a delta between samples.
public final class NetworkSampler {
    private var previousReceived: UInt64 = 0
    private var previousSent: UInt64 = 0
    private var previousTime: CFAbsoluteTime = 0

    public init() {}

    public func sample() -> NetworkSample? {
        let (received, sent) = Self.interfaceTotals()
        let now = CFAbsoluteTimeGetCurrent()

        defer {
            previousReceived = received
            previousSent = sent
            previousTime = now
        }

        guard previousTime > 0 else { return nil }
        let elapsed = now - previousTime
        guard elapsed > 0 else { return nil }

        // Counters reset when an interface goes down; clamp rather than report a
        // nonsense negative rate.
        let downDelta = received >= previousReceived ? received - previousReceived : 0
        let upDelta = sent >= previousSent ? sent - previousSent : 0

        return NetworkSample(
            downloadBytesPerSecond: Double(downDelta) / elapsed,
            uploadBytesPerSecond: Double(upDelta) / elapsed,
            totalReceived: received,
            totalSent: sent
        )
    }

    private static func interfaceTotals() -> (received: UInt64, sent: UInt64) {
        var addresses: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addresses) == 0, let first = addresses else { return (0, 0) }
        defer { freeifaddrs(addresses) }

        var received: UInt64 = 0
        var sent: UInt64 = 0

        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = pointer.pointee
            guard interface.ifa_addr?.pointee.sa_family == UInt8(AF_LINK) else { continue }

            let name = String(cString: interface.ifa_name)
            // Loopback and virtual interfaces would double-count local traffic.
            guard !name.hasPrefix("lo"), !name.hasPrefix("utun"),
                  !name.hasPrefix("gif"), !name.hasPrefix("stf"),
                  !name.hasPrefix("bridge"), !name.hasPrefix("awdl") else { continue }

            guard let data = interface.ifa_data?.assumingMemoryBound(to: if_data.self) else { continue }
            received &+= UInt64(data.pointee.ifi_ibytes)
            sent &+= UInt64(data.pointee.ifi_obytes)
        }
        return (received, sent)
    }
}
