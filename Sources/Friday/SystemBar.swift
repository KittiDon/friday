import SwiftUI
import FridayCore
import FridayMetrics

/// CPU, memory, disk and battery in a single strip.
///
/// These four were a card each, which meant four headers, four borders and
/// roughly four hundred points of panel to read four numbers. They are glanced
/// at together and rarely acted on individually, so they belong on one line.
struct SystemBar: View {
    let store: VitalsStore
    @ObservedObject var speedTest: SpeedTest

    var body: some View {
        Card {
            HStack(alignment: .top, spacing: 0) {
                cpu
                divider
                memory
                divider
                disk
                divider
                battery
            }
            network
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(width: 1, height: 26)
            .padding(.horizontal, 2)
    }

    // MARK: Cells

    private var cpu: some View {
        let busy = store.vitals.cpu?.total.busy
        return StatCell(
            label: "CPU",
            value: busy.map { Format.percent($0) } ?? "—",
            fraction: busy ?? 0,
            tint: loadTint(busy ?? 0)
        )
    }

    private var memory: some View {
        let sample = store.vitals.memory
        return StatCell(
            label: "RAM",
            value: sample.map { Format.percent($0.usedFraction) } ?? "—",
            fraction: sample?.usedFraction ?? 0,
            // Pressure is the honest signal on 8 GB, not the byte count.
            tint: sample.map { pressureTint($0) } ?? .secondary
        )
    }

    private var disk: some View {
        let sample = store.vitals.disk
        return StatCell(
            label: "SSD",
            // Free space is the number worth showing; the meter carries usage.
            value: sample.map { Format.compactBytes($0.available) } ?? "—",
            fraction: sample?.usedFraction ?? 0,
            tint: sample?.isLow == true ? .orange : loadTint(sample?.usedFraction ?? 0)
        )
    }

    private var battery: some View {
        let sample = store.vitals.battery
        return StatCell(
            label: sample?.isCharging == true ? "BAT ⚡" : "BAT",
            value: sample.map { Format.percent($0.charge) } ?? "—",
            fraction: sample?.charge ?? 0,
            tint: batteryTint(sample)
        )
    }

    private func pressureTint(_ sample: MemorySample) -> Color {
        switch sample.pressure {
        case .normal: return loadTint(sample.usedFraction)
        case .warning: return .orange
        case .critical: return .red
        }
    }

    private func batteryTint(_ sample: BatterySample?) -> Color {
        guard let sample else { return .secondary }
        if sample.charge < 0.2 { return .red }
        if sample.isCharging { return .green }
        return .accentColor
    }

    // MARK: Network

    private var network: some View {
        HStack(spacing: 8) {
            if let net = store.vitals.network {
                Text("↓ \(Format.rate(net.downloadBytesPerSecond))")
                Text("↑ \(Format.rate(net.uploadBytesPerSecond))")
            }
            Spacer(minLength: 4)
            speedTestControl
        }
        .font(.system(size: 9))
        .monospacedDigit()
        .foregroundStyle(.tertiary)
    }

    @ViewBuilder
    private var speedTestControl: some View {
        if speedTest.isRunning {
            HStack(spacing: 4) {
                Text(speedTest.phase.label)
                Button("Cancel") { speedTest.cancel() }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
        } else if let down = speedTest.downloadMbps {
            HStack(spacing: 5) {
                Text(String(format: "%.0f↓", down))
                if let up = speedTest.uploadMbps { Text(String(format: "%.0f↑", up)) }
                if let latency = speedTest.latencyMs { Text(String(format: "%.0fms", latency)) }
                Button("Retest") { speedTest.run() }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
            }
        } else {
            Button("Speed test") { speedTest.run() }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
        }
    }
}

/// One column of the bar: label, value, and a hairline meter.
private struct StatCell: View {
    let label: String
    let value: String
    let fraction: Double
    let tint: Color

    var body: some View {
        VStack(spacing: 2) {
            Text(label)
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(.tertiary)
                .kerning(0.4)
            Text(value)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            MeterBar(fraction: fraction, tint: tint, height: 3)
        }
        .frame(maxWidth: .infinity)
    }
}
