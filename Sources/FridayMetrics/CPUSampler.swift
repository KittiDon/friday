import Foundation
import Darwin

public struct CPULoad: Sendable {
    public let user: Double
    public let system: Double
    public let idle: Double
    public let nice: Double

    /// Everything that is not idle — the number people mean by "CPU usage".
    public var busy: Double { min(max(user + system + nice, 0), 1) }
}

/// Per-core and total CPU load, measured as a delta between two samples.
///
/// The kernel reports monotonically increasing tick counters, so a single sample
/// says nothing on its own; the first call establishes a baseline and returns
/// zeroes.
public final class CPUSampler {
    private var previousTicks: [[UInt32]] = []
    public private(set) var coreCount: Int = 0

    public init() {
        coreCount = Int(ProcessInfo.processInfo.activeProcessorCount)
    }

    public struct Sample: Sendable {
        public let total: CPULoad
        public let cores: [CPULoad]
    }

    public func sample() -> Sample? {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0

        let result = host_processor_info(
            mach_host_self(),
            PROCESSOR_CPU_LOAD_INFO,
            &cpuCount,
            &info,
            &infoCount
        )
        guard result == KERN_SUCCESS, let info else { return nil }

        defer {
            vm_deallocate(
                mach_task_self_,
                vm_address_t(UInt(bitPattern: info)),
                vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride)
            )
        }

        let states = Int(CPU_STATE_MAX)
        var current: [[UInt32]] = []
        current.reserveCapacity(Int(cpuCount))

        for core in 0..<Int(cpuCount) {
            let base = core * states
            current.append([
                UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]),
                UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]),
                UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]),
                UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)])
            ])
        }

        defer { previousTicks = current }
        coreCount = current.count

        guard previousTicks.count == current.count else {
            // First sample, or the core count changed underneath us.
            return nil
        }

        var cores: [CPULoad] = []
        cores.reserveCapacity(current.count)
        for (index, ticks) in current.enumerated() {
            cores.append(Self.load(from: previousTicks[index], to: ticks))
        }

        let totalPrevious = Self.sum(previousTicks)
        let totalCurrent = Self.sum(current)
        return Sample(total: Self.load(from: totalPrevious, to: totalCurrent), cores: cores)
    }

    private static func sum(_ ticks: [[UInt32]]) -> [UInt32] {
        var totals: [UInt32] = [0, 0, 0, 0]
        for core in ticks {
            for index in 0..<4 { totals[index] &+= core[index] }
        }
        return totals
    }

    private static func load(from previous: [UInt32], to current: [UInt32]) -> CPULoad {
        // Counters wrap at UInt32; &- keeps the delta correct when they do.
        let deltas = (0..<4).map { Double(current[$0] &- previous[$0]) }
        let total = deltas.reduce(0, +)
        guard total > 0 else { return CPULoad(user: 0, system: 0, idle: 1, nice: 0) }
        return CPULoad(
            user: deltas[0] / total,
            system: deltas[1] / total,
            idle: deltas[2] / total,
            nice: deltas[3] / total
        )
    }
}
