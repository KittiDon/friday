import SwiftUI
import FridayCore

/// Shown only when something is actually wrong.
struct AlertsSection: View {
    @ObservedObject var monitor: AlertMonitor

    var body: some View {
        if !monitor.alerts.isEmpty {
            VStack(spacing: 5) {
                ForEach(monitor.alerts) { alert in
                    row(alert)
                }
            }
        }
    }

    private func row(_ alert: FridayAlert) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: alert.symbol)
                .font(.system(size: 13))
                .foregroundStyle(tint(alert.severity))
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(alert.title)
                    .font(.system(size: 11, weight: .semibold))
                Text(alert.detail)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(9)
        .background(tint(alert.severity).opacity(0.11), in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(tint(alert.severity).opacity(0.3), lineWidth: 1)
        )
    }

    private func tint(_ severity: FridayAlert.Severity) -> Color {
        switch severity {
        case .notice: return .blue
        case .warning: return .orange
        case .serious: return .red
        }
    }
}
