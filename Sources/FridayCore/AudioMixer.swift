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

    /// Per-app volume, 0...2. Absent means untouched.
    @Published public private(set) var volumes: [String: Float] = [:]

    /// bundle identifier -> live tap object (mute; no pipeline)
    private var taps: [String: AudioObjectID] = [:]
    /// bundle identifier -> live gain pipeline (volume; real-time IOProc)
    private var pipelines: [String: Any] = [:]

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
        if #available(macOS 14.2, *) {
            for pipeline in pipelines.values {
                (pipeline as? ProcessGainPipeline)?.cleanUp()
            }
        }
    }

    private static var tapsSupported: Bool {
        if #available(macOS 14.2, *) { return true }
        return false
    }

    public func refresh() {
        processes = AudioProcessList.current(playingOnly: false)

        // An app that quit takes its tap and pipeline with it.
        let live = Set(processes.map(\.bundleID))
        for bundleID in taps.keys where !live.contains(bundleID) {
            destroyTap(for: bundleID)
        }
        for bundleID in pipelines.keys where !live.contains(bundleID) {
            destroyPipeline(for: bundleID)
        }
    }

    public func isMuted(_ process: AudioProcess) -> Bool {
        mutedBundleIDs.contains(process.bundleID)
    }

    public func toggleMute(_ process: AudioProcess) {
        isMuted(process) ? unmute(process) : mute(process)
    }

    // MARK: Volume

    public func volume(for process: AudioProcess) -> Float {
        volumes[process.bundleID] ?? 1.0
    }

    /// Sets an app's playback level, where 1.0 is untouched and 2.0 is double.
    ///
    /// Only a level other than 1.0 builds the real-time pipeline. Returning to
    /// 1.0 tears it down again, so an app at normal volume costs nothing —
    /// which is the whole point on a two-core machine.
    public func setVolume(_ value: Float, for process: AudioProcess) {
        guard #available(macOS 14.2, *) else { return }

        let clamped = max(0, min(value, 2.0))
        let bundleID = process.bundleID

        // Volume and mute are two ways of saying the same thing; muting wins
        // until it is lifted, so adjusting the slider releases it.
        if isMuted(process) { destroyTap(for: bundleID) }

        if abs(clamped - 1.0) < 0.01 {
            destroyPipeline(for: bundleID)
            volumes.removeValue(forKey: bundleID)
            return
        }

        volumes[bundleID] = clamped

        // An existing pipeline just takes the new level; no need to rebuild.
        if let existing = pipelines[bundleID] as? ProcessGainPipeline {
            existing.gain = clamped
            return
        }

        guard let pipeline = ProcessGainPipeline(
            process: process.id,
            name: process.name,
            gain: clamped
        ) else {
            volumes.removeValue(forKey: bundleID)
            lastError = "Could not set the volume for \(process.name)."
            return
        }

        pipelines[bundleID] = pipeline
        lastError = nil
    }

    private func destroyPipeline(for bundleID: String) {
        guard #available(macOS 14.2, *) else { return }
        if let pipeline = pipelines.removeValue(forKey: bundleID) as? ProcessGainPipeline {
            pipeline.cleanUp()
        }
        volumes.removeValue(forKey: bundleID)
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

    /// Restores every app to normal. Called on quit, and available as a panic
    /// button — nothing Friday does to audio should be hard to undo.
    public func unmuteAll() {
        for bundleID in Array(taps.keys) { destroyTap(for: bundleID) }
        for bundleID in Array(pipelines.keys) { destroyPipeline(for: bundleID) }
        mutedBundleIDs.removeAll()
        volumes.removeAll()
    }

    /// True when anything is currently altered.
    public var hasActiveChanges: Bool {
        !mutedBundleIDs.isEmpty || !volumes.isEmpty
    }
}
