import SwiftUI
import FridayCore
import SMCKit

/// Fan mode: the Mac's own curve, an earlier temperature curve, or full speed.
///
/// Both are expressed by moving the fan's *minimum* speed. Manual override is
/// never used, so the Mac can always spin the fan faster than asked — Friday
/// can raise the floor but never hold the fan down.
struct FanControlSection: View {
    let store: VitalsStore

    var body: some View {
        Card {
            SectionHeader(title: "Fan", trailing: rpmLabel)
            if store.fanHelperOutdated {
                outdated
            } else if let status = store.fanControl {
                modePicker(status)
                meter(status)
                explanation
            } else {
                unavailable
            }
        }
    }

    private var rpmLabel: String? {
        // Read directly rather than via the helper: this updates at the panel's
        // own cadence (every second while open), where the helper's STATUS was
        // only refreshed on the slow tick and appeared frozen.
        guard let fan = store.vitals.fans.first else { return nil }
        return String(format: "%.0f RPM", fan.actualRPM)
    }

    private func modePicker(_ status: FanControlStatus) -> some View {
        HStack(spacing: 6) {
            ForEach(FanMode.allCases, id: \.self) { mode in
                button(mode, isSelected: status.mode == mode)
            }
        }
    }

    private func button(_ mode: FanMode, isSelected: Bool) -> some View {
        Button { store.setFanMode(mode) } label: {
            VStack(spacing: 2) {
                Image(systemName: mode == .max ? "fan.fill" : "fan")
                    .font(.system(size: 13))
                Text(mode.title)
                    .font(.system(size: 10, weight: isSelected ? .semibold : .regular))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(isSelected ? tint(mode) : Color.primary.opacity(0.06))
            )
        }
        .buttonStyle(.plain)
    }

    private func tint(_ mode: FanMode) -> Color {
        mode == .max ? .orange : .accentColor
    }

    private func meter(_ status: FanControlStatus) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            MeterBar(
                fraction: liveLoadFraction(status),
                tint: status.mode == .max ? .orange : loadTint(status.loadFraction)
            )
            HStack {
                Text(String(format: "%.0f", status.stockMinimum))
                Spacer()
                Text(String(format: "%.0f RPM", status.maximum))
            }
            .font(.system(size: 9))
            .monospacedDigit()
            .foregroundStyle(.tertiary)
        }
    }

    /// Meter follows the live reading too, not the helper's last answer.
    private func liveLoadFraction(_ status: FanControlStatus) -> Double {
        guard let fan = store.vitals.fans.first else { return status.loadFraction }
        let span = status.maximum - status.stockMinimum
        guard span > 0 else { return 0 }
        return min(max((fan.actualRPM - status.stockMinimum) / span, 0), 1)
    }

    private var explanation: some View {
        Text(store.fanMode.detail)
            .font(.system(size: 10))
            .foregroundStyle(.tertiary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The helper is installed separately, so it can lag behind the app. Saying
    /// so plainly beats letting it look like a hardware fault.
    private var outdated: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Helper is out of date")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.orange)
            Text("The installed helper was built before this version of Friday. Reinstall it:")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Tools/install-fan-helper.sh --force")
                .font(.system(size: 9, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }

    private var unavailable: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Helper not installed")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Text("Fan control needs a small root helper, because writing fan settings requires it. Run Tools/install-fan-helper.sh from the Friday folder.")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
