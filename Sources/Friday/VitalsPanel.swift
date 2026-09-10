import SwiftUI
import FridayCore

enum PanelTab: String, CaseIterable, Identifiable {
    case vitals = "Vitals"
    case audio = "Audio"
    case windows = "Windows"
    case text = "Text"
    case disk = "Disk"

    var id: String { rawValue }
}

struct VitalsPanel: View {
    @ObservedObject var store: VitalsStore
    @ObservedObject var clipboard: ClipboardHistory
    @ObservedObject var cleaner: Cleaner
    @ObservedObject var uninstaller: Uninstaller
    @ObservedObject var snippets: SnippetEngine
    @ObservedObject var capture: ScreenCapture
    @ObservedObject var mixer: AudioMixer
    @ObservedObject var keepAwake: KeepAwake
    @ObservedObject var settings: FridaySettings
    @ObservedObject var alerts: AlertMonitor
    @ObservedObject var clipboardPrivacy: ClipboardPrivacy
    @ObservedObject var speedTest: SpeedTest
    var onQuit: () -> Void

    @State private var tab: PanelTab = .vitals

    var body: some View {
        VStack(spacing: 0) {
            header
            tabs
            Divider()
            content
            Divider()
            footer
        }
        .frame(width: 334)
    }

    private var header: some View {
        HStack {
            Text("Friday")
                .font(.system(size: 13, weight: .semibold))
            Spacer()
            Text(machineName)
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .padding(.top, 9)
        .padding(.bottom, 7)
    }

    private var tabs: some View {
        Picker("", selection: $tab) {
            ForEach(PanelTab.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
    }

    private var content: some View {
        ScrollView {
            Group {
                switch tab {
                case .vitals: vitals
                case .audio: AudioSection(mixer: mixer)
                case .windows: WindowsSection(store: store)
                case .text: textTools
                case .disk: DiskSection(cleaner: cleaner, uninstaller: uninstaller)
                }
            }
            .padding(10)
        }
        .frame(height: 430)
    }

    /// Capture, snippets and clipboard together: everything that moves text
    /// in and out of other apps.
    private var textTools: some View {
        VStack(spacing: 8) {
            CaptureSection(capture: capture)
            SnippetsSection(snippets: snippets, accessibilityTrusted: store.accessibilityTrusted)
            ClipboardSection(clipboard: clipboard, privacy: clipboardPrivacy)
        }
    }

    private var vitals: some View {
        VStack(spacing: 8) {
            AlertsSection(monitor: alerts)
            ToolsSection(keepAwake: keepAwake)
            ThermalSection(store: store)
            FanControlSection(store: store)
            CPUSection(store: store)
            MemorySection(store: store)
            BatterySection(store: store)
            StorageSection(store: store, speedTest: speedTest)
            SettingsSection(settings: settings)
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(store.cadence.interval == nil ? Color.secondary : Color.green)
                .frame(width: 5, height: 5)
            Text(store.cadence.label)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            Spacer()
            Button("Quit", action: onQuit)
                .buttonStyle(.plain)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var machineName: String {
        Host.current().localizedName ?? "Mac"
    }
}
