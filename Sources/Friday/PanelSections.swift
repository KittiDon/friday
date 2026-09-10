import SwiftUI
import FridayCore
import FridayMetrics

// Each section is its own small view. Beyond keeping the panel readable, it
// keeps SwiftUI's type-checker fast, which matters on a two-core machine.

struct ThermalSection: View {
    let store: VitalsStore

    var body: some View {
        Card {
            SectionHeader(title: "Thermals", trailing: fanSummary)
            if let temperature = store.vitals.cpuTemperature {
                headline(temperature)
                Sparkline(
                    values: store.temperatureHistory.values,
                    tint: store.thermalStatus.tint,
                    range: nil
                )
                .frame(height: 28)
            } else {
                Text(store.smcError ?? "No sensor data")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            fanMeter
            advice
        }
    }

    private func headline(_ temperature: Double) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(Format.temperature(temperature))
                .font(.system(size: 26, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(store.thermalStatus.tint)
            Text(store.thermalStatus.label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            Spacer()
            if let hottest = store.vitals.temperatures.first {
                Text(hottest.label)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
        }
    }

    @ViewBuilder
    private var fanMeter: some View {
        if let fan = store.vitals.fans.first {
            VStack(alignment: .leading, spacing: 4) {
                StatRow(
                    label: "Fan",
                    value: String(format: "%.0f RPM", fan.actualRPM),
                    tint: loadTint(fan.loadFraction)
                )
                MeterBar(fraction: fan.loadFraction, tint: loadTint(fan.loadFraction))
            }
        }
    }

    @ViewBuilder
    private var advice: some View {
        if let advice = store.thermalStatus.advice {
            Text(advice)
                .font(.system(size: 10))
                .foregroundStyle(store.thermalStatus.tint)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var fanSummary: String? {
        guard let fan = store.vitals.fans.first else { return nil }
        return String(format: "%.0f–%.0f RPM", fan.minimumRPM, fan.maximumRPM)
    }
}

struct CPUSection: View {
    let store: VitalsStore

    var body: some View {
        Card {
            SectionHeader(title: "CPU", trailing: coreSummary)
            if let sample = store.vitals.cpu {
                StatRow(
                    label: "Total",
                    value: Format.percent(sample.total.busy),
                    tint: loadTint(sample.total.busy)
                )
                Sparkline(values: store.cpuHistory.values, tint: .accentColor)
                    .frame(height: 24)
                breakdown(sample)
                cores(sample)
            } else {
                Text("Sampling…").font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
    }

    private func breakdown(_ sample: CPUSampler.Sample) -> some View {
        HStack(spacing: 12) {
            Text("user \(Format.percent(sample.total.user))")
            Text("sys \(Format.percent(sample.total.system))")
            Text("idle \(Format.percent(sample.total.idle))")
        }
        .font(.system(size: 10))
        .monospacedDigit()
        .foregroundStyle(.tertiary)
    }

    private func cores(_ sample: CPUSampler.Sample) -> some View {
        HStack(spacing: 5) {
            ForEach(Array(sample.cores.enumerated()), id: \.offset) { _, core in
                MeterBar(fraction: core.busy, tint: loadTint(core.busy), height: 4)
            }
        }
    }

    private var coreSummary: String? {
        guard let count = store.vitals.cpu?.cores.count else { return nil }
        return "\(count) threads"
    }
}

struct MemorySection: View {
    let store: VitalsStore

    var body: some View {
        Card {
            SectionHeader(title: "Memory", trailing: store.vitals.memory.map { Format.bytes($0.total) })
            if let memory = store.vitals.memory {
                StatRow(
                    label: "Used",
                    value: "\(Format.bytes(memory.used))  (\(Format.percent(memory.usedFraction)))",
                    tint: loadTint(memory.usedFraction)
                )
                MeterBar(fraction: memory.usedFraction, tint: loadTint(memory.usedFraction))
                StatRow(label: "Pressure", value: memory.pressure.label, tint: pressureTint(memory))
                StatRow(label: "Compressed", value: Format.bytes(memory.compressed))
                swap(memory)
            } else {
                Text("Sampling…").font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func swap(_ memory: MemorySample) -> some View {
        if memory.swapUsed > 0 {
            StatRow(
                label: "Swap",
                value: "\(Format.bytes(memory.swapUsed)) of \(Format.bytes(memory.swapTotal))",
                tint: memory.swapUsed > memory.swapTotal / 2 ? .orange : nil
            )
        }
    }

    private func pressureTint(_ memory: MemorySample) -> Color? {
        switch memory.pressure {
        case .normal: return .green
        case .warning: return .orange
        case .critical: return .red
        }
    }
}

struct BatterySection: View {
    let store: VitalsStore

    var body: some View {
        Card {
            SectionHeader(title: "Battery", trailing: store.vitals.battery.map { "\($0.cycleCount) cycles" })
            if let battery = store.vitals.battery {
                StatRow(
                    label: "Charge",
                    value: Format.percent(battery.charge),
                    tint: battery.charge < 0.2 ? .red : nil
                )
                MeterBar(
                    fraction: battery.charge,
                    tint: battery.charge < 0.2 ? .red : (battery.isCharging ? .green : .accentColor)
                )
                StatRow(label: "Health", value: healthValue(battery), tint: healthTint(battery))
                power(battery)
                remaining(battery)
            } else {
                Text("No battery data").font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
    }

    private func healthValue(_ battery: BatterySample) -> String {
        "\(Format.percent(battery.health)) — \(battery.healthVerdict)"
    }

    private func healthTint(_ battery: BatterySample) -> Color? {
        battery.health >= 0.85 ? .green : (battery.health >= 0.7 ? .yellow : .orange)
    }

    @ViewBuilder
    private func power(_ battery: BatterySample) -> some View {
        if let watts = battery.watts {
            StatRow(
                label: battery.isCharging ? "Charging at" : "Drawing",
                value: String(format: "%.1f W", abs(watts)),
                tint: abs(watts) > 20 ? .orange : nil
            )
        }
    }

    @ViewBuilder
    private func remaining(_ battery: BatterySample) -> some View {
        if let time = battery.timeRemaining {
            StatRow(label: battery.isCharging ? "Until full" : "Remaining", value: Format.duration(time))
        }
    }
}

struct StorageSection: View {
    let store: VitalsStore
    @ObservedObject var speedTest: SpeedTest

    var body: some View {
        Card {
            SectionHeader(title: "Disk & Network")
            disk
            network
            speed
        }
    }

    /// The connection test lives beside the live rates it complements.
    @ViewBuilder
    private var speed: some View {
        Divider().padding(.vertical, 1)
        if speedTest.isRunning {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(speedTest.phase.label)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { speedTest.cancel() }
                    .buttonStyle(.plain)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        } else {
            speedResults
        }
    }

    @ViewBuilder
    private var speedResults: some View {
        if let down = speedTest.downloadMbps {
            StatRow(label: "Download", value: String(format: "%.1f Mbps", down))
        }
        if let up = speedTest.uploadMbps {
            StatRow(label: "Upload", value: String(format: "%.1f Mbps", up))
        }
        if let latency = speedTest.latencyMs {
            StatRow(label: "Latency", value: String(format: "%.0f ms", latency))
        }
        if let error = speedTest.error {
            Text(error)
                .font(.system(size: 10))
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
        Button(speedTest.downloadMbps == nil ? "Test connection" : "Test again") {
            speedTest.run()
        }
        .buttonStyle(.plain)
        .font(.system(size: 10, weight: .medium))
        .foregroundStyle(Color.accentColor)
    }

    @ViewBuilder
    private var disk: some View {
        if let disk = store.vitals.disk {
            StatRow(
                label: "Free",
                value: Format.bytes(disk.available),
                tint: disk.isLow ? .orange : nil
            )
            MeterBar(fraction: disk.usedFraction, tint: loadTint(disk.usedFraction))
        }
    }

    @ViewBuilder
    private var network: some View {
        if let network = store.vitals.network {
            StatRow(label: "Down", value: Format.rate(network.downloadBytesPerSecond))
            StatRow(label: "Up", value: Format.rate(network.uploadBytesPerSecond))
        }
    }
}
