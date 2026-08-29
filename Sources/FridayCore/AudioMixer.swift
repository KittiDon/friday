import Foundation
import CoreAudio
import Combine

/// Per-application audio control.
///
/// Muting exploits a property of the tap API rather than building an audio
/// pipeline: a tap declared `CATapMutedWhenTapped` silences the tapped
/// process's own output for as long as the tap exists. Friday creates the tap
/// and simply never reads it, so an app can be muted with no mixing, no
/// aggregate device, and no per-sample CPU cost at all — which matters a great
/// deal on a 1.6 GHz dual-core.
///
/// Every tap is destroyed on quit. A tap that outlived Friday would leave an
/// app silently muted with no visible cause, so cleanup is not optional.
@MainActor
public final class AudioMixer: ObservableObject {
    @Published public private(set) var processes: [AudioProcess] = []
    @Published public private(set) var mutedBundleIDs: Set<String> = []
    @Published public private(set) var isAvailable = false
    @Published public private(set) var lastError: String?

    /// bundle identifier -> live tap object
    private var taps: [String: AudioObjectID] = [:]

    public init() {
        isAvailable = Self.tapsSupported
        refresh()
    }

    deinit {
        // Cannot hop to the main actor from deinit, so tear down directly.
        for tap in taps.values where tap != AudioObjectID(kAudioObjectUnknown) {
            if #available(macOS 14.2, *) {
                AudioHardwareDestroyProcessTap(tap)
            }
        }
    }

    private static var tapsSupported: Bool {
        if #available(macOS 14.2, *) { return true }
        return false
    }

    public func refresh() {
        processes = AudioProcessList.current(playingOnly: false)

        // An app that quit takes its tap with it.
        let live = Set(processes.map(\.bundleID))
        for bundleID in taps.keys where !live.contains(bundleID) {
            destroyTap(for: bundleID)
        }
    }

    public func isMuted(_ process: AudioProcess) -> Bool {
        mutedBundleIDs.contains(process.bundleID)
    }

    public func toggleMute(_ process: AudioProcess) {
        isMuted(process) ? unmute(process) : mute(process)
    }

    // MARK: Muting

    private func mute(_ process: AudioProcess) {
        guard #available(macOS 14.2, *) else {
            lastError = "Per-app audio needs macOS 14.2 or newer."
            return
        }
        guard taps[process.bundleID] == nil else { return }

        let description = CATapDescription(stereoMixdownOfProcesses: [process.id])
        // The point of the exercise: silence the process while tapped.
        description.muteBehavior = .mutedWhenTapped
        // Private keeps the tap out of other apps' device lists.
        description.isPrivate = true
        description.name = "Friday mute — \(process.name)"

        var tapID = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateProcessTap(description, &tapID)

        guard status == noErr, tapID != AudioObjectID(kAudioObjectUnknown) else {
            lastError = "Could not mute \(process.name) (OSStatus \(status))."
            return
        }

        taps[process.bundleID] = tapID
        mutedBundleIDs.insert(process.bundleID)
        lastError = nil
    }

    private func unmute(_ process: AudioProcess) {
        destroyTap(for: process.bundleID)
    }

    private func destroyTap(for bundleID: String) {
        guard let tap = taps.removeValue(forKey: bundleID) else {
            mutedBundleIDs.remove(bundleID)
            return
        }
        if #available(macOS 14.2, *), tap != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyProcessTap(tap)
        }
        mutedBundleIDs.remove(bundleID)
    }

    /// Restores every app. Called on quit, and available as a panic button.
    public func unmuteAll() {
        for bundleID in Array(taps.keys) { destroyTap(for: bundleID) }
        mutedBundleIDs.removeAll()
    }
}
