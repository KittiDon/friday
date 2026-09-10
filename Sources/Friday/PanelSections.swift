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




