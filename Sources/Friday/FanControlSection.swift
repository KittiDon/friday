import SwiftUI
import FridayCore

/// Fan floor control.
///
/// The slider sets a *minimum* speed only. The SMC keeps its own curve and can
/// always spin faster than this — which is why there is no way here to slow the
/// fan below what the hardware wants, only to stop it idling too low.
struct FanControlSection: View {
    let store: VitalsStore

    /// Local while dragging, so the slider stays smooth and the helper is only
    /// written to when the user lets go.
    @State private var draft: Double?

    var body: some View {
        Card {
            SectionHeader(title: "Fan floor", trailing: trailingLabel)
            if let status = store.fanControl {
                slider(status)
                readout(status)
                explanation
            } else {
                unavailable
            }
        }
    }

    // MARK: Installed

    private func slider(_ status: FanControlStatus) -> some View {
        Slider(
            value: Binding(
                get: { draft ?? status.currentFloor },
                set: { draft = $0 }
            ),
            in: status.stockMinimum...status.maximum,
            step: 100,
            onEditingChanged: { editing in
                guard !editing, let value = draft else { return }
                store.setFanFloor(value)
                draft = nil
            }
        )
        .controlSize(.small)
    }

    private func readout(_ status: FanControlStatus) -> some View {
        HStack {
            Text(String(format: "%.0f RPM minimum", draft ?? status.currentFloor))
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(status.isModified ? Color.accentColor : .primary)
            Spacer()
            if status.isModified {
                Button("Reset") { store.resetFanFloor() }
                    .buttonStyle(.plain)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var explanation: some View {
        Text("Sets a minimum only. The Mac stays in charge and can always spin faster.")
            .font(.system(size: 10))
            .foregroundStyle(.tertiary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var trailingLabel: String? {
        guard let status = store.fanControl else { return nil }
        return String(format: "stock %.0f", status.stockMinimum)
    }

    // MARK: Not installed

    private var unavailable: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Helper not installed")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Text("Fan control needs a small root helper, because writing fan settings requires it. Run Tools/install-fan-helper.sh")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
