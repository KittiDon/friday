import SwiftUI
import FridayCore

struct SettingsSection: View {
    @ObservedObject var settings: FridaySettings
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @State private var expanded = false

    var body: some View {
        Card {
            SectionHeader(title: "Settings", trailing: expanded ? "hide" : "show")
                .contentShape(Rectangle())
                .onTapGesture { expanded.toggle() }
            if expanded { body_ }
        }
    }

    private var body_: some View {
        VStack(alignment: .leading, spacing: 9) {
            readoutPicker
            Divider()
            alertControls
            Divider()
            loginToggle
        }
    }

    // MARK: Menu bar

    private var readoutPicker: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Menu bar shows")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
            HStack(spacing: 4) {
                ForEach(MenuBarReadout.all, id: \.item.rawValue) { entry in
                    chip(entry.item, entry.label)
                }
            }
        }
    }

    private func chip(_ item: MenuBarReadout, _ label: String) -> some View {
        let on = settings.readout.contains(item)
        return Button {
            if on { settings.readout.remove(item) } else { settings.readout.insert(item) }
        } label: {
            Text(label)
                .font(.system(size: 9, weight: on ? .semibold : .regular))
                .foregroundStyle(on ? Color.white : Color.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(on ? Color.accentColor : Color.primary.opacity(0.08))
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: Alerts

    private var alertControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: $settings.alertsEnabled) {
                Text("Alerts").font(.system(size: 11))
            }
            .toggleStyle(.switch)
            .controlSize(.mini)

            if settings.alertsEnabled {
                Toggle(isOn: $settings.runawayDetectionEnabled) {
                    Text("Detect stuck processes").font(.system(size: 11))
                }
                .toggleStyle(.switch)
                .controlSize(.mini)

                temperatureSlider
            }
        }
    }

    private var temperatureSlider: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("Warn above")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(String(format: "%.0f °C", settings.temperatureThreshold))
                    .font(.system(size: 10, weight: .medium))
                    .monospacedDigit()
            }
            Slider(value: $settings.temperatureThreshold, in: 75...100, step: 1)
                .controlSize(.mini)
        }
    }

    // MARK: Login

    private var loginToggle: some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle(isOn: Binding(
                get: { launchAtLogin },
                set: { launchAtLogin = LaunchAtLogin.set($0) }
            )) {
                Text("Start at login").font(.system(size: 11))
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .disabled(!LaunchAtLogin.isAvailable)

            if !LaunchAtLogin.isAvailable {
                Text("Move Friday.app to /Applications first.")
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
            }
        }
    }
}
