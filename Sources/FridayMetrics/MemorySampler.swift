import Foundation
import Darwin

public enum MemoryPressure: Int, Sendable {
    case normal = 1
    case warning = 2
    case critical = 4

    public var label: String {
        switch self {
        case .normal: return "Normal"
        case .warning: return "Warning"
        case .critical: return "Critical"
        }
    }
}

public struct MemorySample: Sendable {
    public let total: UInt64
    public let active: UInt64
    public let inactive: UInt64
    public let wired: UInt64
    public let compressed: UInt64
    public let free: UInt64
    public let swapUsed: UInt64
    public let swapTotal: UInt64
    public let pressure: MemoryPressure

    public init(
        total: UInt64, active: UInt64, inactive: UInt64, wired: UInt64,
        compressed: UInt64, free: UInt64, swapUsed: UInt64, swapTotal: UInt64,
        pressure: MemoryPressure
    ) {
        self.total = total
        self.active = active
        self.inactive = inactive
        self.wired = wired
        self.compressed = compressed
        self.free = free
        self.swapUsed = swapUsed
        self.swapTotal = swapTotal
        self.pressure = pressure
    }

    /// What Activity Monitor calls "Memory Used": app memory, wired and compressed.
    public var used: UInt64 { active + wired + compressed }

    public var usedFraction: Double {
        guard total > 0 else { return 0 }
        return min(Double(used) / Double(total), 1)
    }
}

/// Reads system memory from the Mach kernel.
///
/// On an 8 GB machine the figure that matters is pressure, not raw free bytes —
/// macOS will happily run with almost nothing "free" and be perfectly healthy.
public final class MemorySampler {
    private let pageSize: UInt64
    public let totalMemory: UInt64

    public init() {
        pageSize = UInt64(vm_kernel_page_size)
        totalMemory = ProcessInfo.processInfo.physicalMemory
    }

    public func sample() -> MemorySample? {
        var stats = vm_statistics64_data_t()
        var count = UInt32(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)

        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, rebound, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }

        let swap = Self.swapUsage()
        return MemorySample(
            total: totalMemory,
            active: UInt64(stats.active_count) * pageSize,
            inactive: UInt64(stats.inactive_count) * pageSize,
            wired: UInt64(stats.wire_count) * pageSize,
            compressed: UInt64(stats.compressor_page_count) * pageSize,
            free: UInt64(stats.free_count) * pageSize,
            swapUsed: swap.used,
            swapTotal: swap.total,
            pressure: Self.pressure()
        )
    }

    /// The kernel's own pressure verdict, rather than one inferred from byte counts.
    static func pressure() -> MemoryPressure {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let result = sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0)
        guard result == 0, let pressure = MemoryPressure(rawValue: Int(level)) else {
            return .normal
        }
        return pressure
    }

    static func swapUsage() -> (used: UInt64, total: UInt64) {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else {
            return (0, 0)
        }
        return (usage.xsu_used, usage.xsu_total)
    }
}
