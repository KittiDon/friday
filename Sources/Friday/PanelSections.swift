import SwiftUI
import FridayCore
import FridayMetrics

// Each section is its own small view. Beyond keeping the panel readable, it
// keeps SwiftUI's type-checker fast, which matters on a two-core machine.

struct ThermalSection: View {
    let store: VitalsStore

    var body: some View {
        Card {
            SectionHeader(title: "Thermals", trailing: hottestLabel)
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

    /// Which sensor is driving the headline number, not a second fan readout.
    private var hottestLabel: String? {
        store.vitals.temperatures.first.map(\.label)
    }
}




