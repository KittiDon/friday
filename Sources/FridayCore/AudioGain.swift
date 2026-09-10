import Foundation
import CoreAudio
import AudioToolbox

/// A real-time gain stage for one application's audio.
///
/// Muting needs no pipeline — a tap that silences a process and is never read
/// costs nothing. Changing *volume* does need one, because the original output
/// has to be silenced and re-rendered at a different level:
///
///   1. tap the process with `CATapMutedWhenTapped`, silencing its own output
///   2. build a private aggregate device holding that tap and the real output
///   3. run an IOProc that copies tap audio to the output, scaled by gain
///
/// The IOProc is a real-time thread: it allocates nothing, takes no locks, and
/// reads the gain through a single pointer. Everything it needs is set up
/// before it starts and torn down after it stops.
@available(macOS 14.2, *)
public final class ProcessGainPipeline {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?

    /// Heap-allocated so the real-time block can read it without capturing self.
    private let gainPointer: UnsafeMutablePointer<Float>

    public let processName: String

    public var gain: Float {
        get { gainPointer.pointee }
        set { gainPointer.pointee = max(0, min(newValue, 2.0)) }
    }

    // MARK: Setup

    public init?(process: AudioObjectID, name: String, gain initialGain: Float) {
        self.processName = name
        self.gainPointer = UnsafeMutablePointer<Float>.allocate(capacity: 1)
        self.gainPointer.initialize(to: max(0, min(initialGain, 2.0)))

        guard let outputUID = Self.defaultOutputDeviceUID() else {
            cleanUp()
            return nil
        }
        guard let tapUUID = createTap(for: process, name: name) else {
            cleanUp()
            return nil
        }
        guard createAggregate(outputUID: outputUID, tapUUID: tapUUID, name: name) else {
            cleanUp()
            return nil
        }
        guard startIOProc() else {
            cleanUp()
            return nil
        }
    }

    deinit {
        cleanUp()
        releaseGainStorage()
    }

    private static func defaultOutputDeviceUID() -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device
        ) == noErr, device != kAudioObjectUnknown else { return nil }

        var uidAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var uid: CFString?
        var uidSize = UInt32(MemoryLayout<CFString?>.size)
        let status = withUnsafeMutablePointer(to: &uid) {
            AudioObjectGetPropertyData(device, &uidAddress, 0, nil, &uidSize, $0)
        }
        guard status == noErr, let uid else { return nil }
        return uid as String
    }

    private func createTap(for process: AudioObjectID, name: String) -> String? {
        let description = CATapDescription(stereoMixdownOfProcesses: [process])
        // The app's own output is silenced; this pipeline replaces it.
        description.muteBehavior = .mutedWhenTapped
        description.isPrivate = true
        description.isExclusive = false
        description.name = "Friday gain — \(name)"

        var created = AudioObjectID(kAudioObjectUnknown)
        guard AudioHardwareCreateProcessTap(description, &created) == noErr,
              created != kAudioObjectUnknown else { return nil }

        tapID = created
        return description.uuid.uuidString
    }

    private func createAggregate(outputUID: String, tapUUID: String, name: String) -> Bool {
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Friday — \(name)",
            kAudioAggregateDeviceUIDKey: "com.kirtan.friday.mix.\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            // Private keeps it out of Sound preferences and other apps' pickers.
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: outputUID]
            ],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapDriftCompensationKey: true,
                    kAudioSubTapUIDKey: tapUUID
                ]
            ]
        ]

        var created = AudioObjectID(kAudioObjectUnknown)
        guard AudioHardwareCreateAggregateDevice(description as CFDictionary, &created) == noErr,
              created != kAudioObjectUnknown else { return false }

        aggregateID = created
        return true
    }

    private func startIOProc() -> Bool {
        let gain = gainPointer

        var created: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(
            &created,
            aggregateID,
            nil
        ) { _, inputData, _, outputData, _ in
            // Real-time thread. No allocation, no locks, no Swift runtime calls
            // that could block — just a scaled copy.
            let input = UnsafeMutableAudioBufferListPointer(
                UnsafeMutablePointer(mutating: inputData)
            )
            let output = UnsafeMutableAudioBufferListPointer(outputData)
            let level = gain.pointee

            for index in 0..<output.count {
                let destination = output[index]
                guard let destinationData = destination.mData else { continue }

                guard index < input.count, let sourceData = input[index].mData else {
                    // Nothing to render: emit silence rather than stale audio.
                    memset(destinationData, 0, Int(destination.mDataByteSize))
                    continue
                }

                let bytes = min(input[index].mDataByteSize, destination.mDataByteSize)
                let samples = Int(bytes) / MemoryLayout<Float>.size
                let source = sourceData.assumingMemoryBound(to: Float.self)
                let target = destinationData.assumingMemoryBound(to: Float.self)

                for sample in 0..<samples {
                    target[sample] = source[sample] * level
                }

                // Any remaining output beyond what the tap supplied is silence.
                if destination.mDataByteSize > bytes {
                    memset(
                        destinationData.advanced(by: Int(bytes)),
                        0,
                        Int(destination.mDataByteSize - bytes)
                    )
                }
            }
        }

        guard status == noErr, let created else { return false }
        procID = created

        guard AudioDeviceStart(aggregateID, created) == noErr else {
            AudioDeviceDestroyIOProcID(aggregateID, created)
            procID = nil
            return false
        }
        return true
    }

    // MARK: Teardown

    /// Reverses setup in order. Anything already gone is skipped, so this is
    /// safe to call from a failed initialiser as well as from deinit.
    public func cleanUp() {
        if let procID, aggregateID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID)
        }
        procID = nil

        if aggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }

        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    /// Frees the gain slot. Separate from cleanUp because cleanUp may run twice.
    private func releaseGainStorage() {
        gainPointer.deinitialize(count: 1)
        gainPointer.deallocate()
    }
}
