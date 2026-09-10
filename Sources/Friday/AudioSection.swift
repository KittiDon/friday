import SwiftUI
import FridayCore

struct AudioSection: View {
    @ObservedObject var mixer: AudioMixer

    var body: some View {
        VStack(spacing: 8) {
            Card {
                SectionHeader(title: "Apps with audio", trailing: trailing)
                if !mixer.isAvailable {
                    unsupported
                } else if mixer.processes.isEmpty {
                    empty
                } else {
                    list
                }
                if let error = mixer.lastError {
                    Text(error)
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            explanation
        }
    }

    private var trailing: String? {
        let playing = mixer.processes.filter(\.isPlaying).count
        return playing > 0 ? "\(playing) playing" : nil
    }

    private var list: some View {
        VStack(spacing: 3) {
            ForEach(mixer.processes) { process in
                AudioRow(process: process, mixer: mixer)
            }
        }
    }

    private var empty: some View {
        Text("Nothing is using audio right now.")
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
    }

    private var unsupported: some View {
        Text("Per-app audio needs macOS 14.2 or newer.")
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
    }

    private var explanation: some View {
        HStack(spacing: 6) {
            Text("Muting is free. Anything other than 100% runs a live mixer.")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
            Spacer(minLength: 4)
            if mixer.hasActiveChanges {
                Button("Reset all") { mixer.unmuteAll() }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.accentColor)
            }
        }
        .padding(.horizontal, 2)
    }
}

private struct AudioRow: View {
    let process: AudioProcess
    @ObservedObject var mixer: AudioMixer

    /// Local while dragging so the slider stays smooth; the pipeline is only
    /// told the final value.
    @State private var draft: Float?

    var body: some View {
        VStack(spacing: 4) {
            header
            slider
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 6))
        .opacity(process.isPlaying ? 1 : 0.7)
    }

    private var header: some View {
        HStack(spacing: 7) {
            icon
            VStack(alignment: .leading, spacing: 0) {
                Text(process.name)
                    .font(.system(size: 11))
                    .lineLimit(1)
                if process.isPlaying {
                    Text("playing")
                        .font(.system(size: 9))
                        .foregroundStyle(.green)
                }
            }
            Spacer(minLength: 4)
            Text(levelLabel)
                .font(.system(size: 9, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(levelTint)
            muteButton
        }
    }

    private var slider: some View {
        Slider(
            value: Binding(
                get: { Double(draft ?? mixer.volume(for: process)) },
                set: { draft = Float($0) }
            ),
            in: 0...2,
            onEditingChanged: { editing in
                guard !editing, let value = draft else { return }
                mixer.setVolume(value, for: process)
                draft = nil
            }
        )
        .controlSize(.mini)
        .disabled(muted)
        .opacity(muted ? 0.4 : 1)
    }

    private var currentLevel: Float {
        draft ?? mixer.volume(for: process)
    }

    private var levelLabel: String {
        muted ? "muted" : "\(Int(currentLevel * 100))%"
    }

    private var levelTint: Color {
        if muted { return .orange }
        if currentLevel > 1.05 { return .orange }
        if abs(currentLevel - 1.0) < 0.01 { return .secondary }
        return .accentColor
    }

    @ViewBuilder
    private var icon: some View {
        if let image = process.icon {
            Image(nsImage: image)
                .resizable()
                .frame(width: 15, height: 15)
        } else {
            Image(systemName: "app.dashed")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .frame(width: 15)
        }
    }

    private var muteButton: some View {
        Button { mixer.toggleMute(process) } label: {
            Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2")
                .font(.system(size: 11))
                .foregroundStyle(muted ? Color.orange : Color.secondary)
        }
        .buttonStyle(.plain)
    }

    private var muted: Bool { mixer.isMuted(process) }
}
