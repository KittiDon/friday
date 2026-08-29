import SwiftUI
import FridayCore

enum PanelTab: String, CaseIterable, Identifiable {
    case vitals = "Vitals"
    case windows = "Windows"
    case clipboard = "Clips"
    case disk = "Disk"

    var id: String { rawValue }
}

struct VitalsPanel: View {
    @ObservedObject var store: VitalsStore
    @ObservedObject var clipboard: ClipboardHistory
    @ObservedObject var cleaner: Cleaner
    @ObservedObject var uninstaller: Uninstaller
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
        .frame(width: 306)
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
                case .windows: WindowsSection(store: store)
                case .clipboard: ClipboardSection(clipboard: clipboard)
                case .disk: DiskSection(cleaner: cleaner, uninstaller: uninstaller)
                }
            }
            .padding(10)
        }
        .frame(height: 430)
    }

    private var vitals: some View {
        VStack(spacing: 8) {
            ThermalSection(store: store)
            FanControlSection(store: store)
            CPUSection(store: store)
            MemorySection(store: store)
            BatterySection(store: store)
            StorageSection(store: store)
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
