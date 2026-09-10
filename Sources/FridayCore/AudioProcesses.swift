import Foundation
import CoreAudio
import AppKit
import Combine
import Darwin

public struct AudioProcess: Identifiable, Sendable, Equatable {
    public let id: AudioObjectID
    public let bundleID: String
    public let pid: pid_t
    public let isPlaying: Bool

    /// A human name, resolved from the running application where possible.
    public var name: String {
        if pid > 0,
           let app = NSRunningApplication(processIdentifier: pid),
           let localized = app.localizedName {
            return localized
        }
        if bundleID.hasPrefix("pid:") {
            // No bundle: ask the process table what this actually is.
            var name = [CChar](repeating: 0, count: 1024)
            if proc_name(pid, &name, UInt32(name.count)) > 0 {
                return String(cString: name)
            }
            return "PID \(pid)"
        }

        // Fall back to the last meaningful component of the bundle identifier.
        let parts = bundleID.split(separator: ".")
        if let last = parts.last, last != "helper" { return String(last).capitalized }
        if parts.count >= 2 { return String(parts[parts.count - 2]).capitalized }
        return bundleID
    }

    public var icon: NSImage? {
        guard pid > 0, let app = NSRunningApplication(processIdentifier: pid) else { return nil }
        return app.icon
    }
}

/// Reads Core Audio's list of processes that have audio.
public enum AudioProcessList {
    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var property = address(selector)
        var size = UInt32(MemoryLayout<CFString?>.size)
        var value: CFString?
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(object, &property, 0, nil, &size, $0)
        }
        guard status == noErr, let value else { return nil }
        return value as String
    }

    public static func integer(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var property = address(selector)
        var size = UInt32(MemoryLayout<UInt32>.size)
        var value: UInt32 = 0
        let status = AudioObjectGetPropertyData(object, &property, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }

    /// Everything Core Audio currently knows about, newest first.
    ///
    /// Helper processes are filtered out: browsers register several, and only
    /// the one actually producing sound is worth showing.
    public static func current(playingOnly: Bool) -> [AudioProcess] {
        var property = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject), &property, 0, nil, &size
        ) == noErr else { return [] }

        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var objects = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &property, 0, nil, &size, &objects
        ) == noErr else { return [] }

        var seen: Set<String> = []
        var result: [AudioProcess] = []

        for object in objects {
            let playing = (integer(object, kAudioProcessPropertyIsRunningOutput) ?? 0) != 0
            if playingOnly && !playing { continue }

            let pid = integer(object, kAudioProcessPropertyPID).map { pid_t(bitPattern: $0) } ?? -1
            let rawBundle = string(object, kAudioProcessPropertyBundleID) ?? ""

            // Command line tools have no bundle identifier at all — `afplay` is
            // the obvious example. Dropping those would hide real audio, so they
            // are keyed by PID instead.
            let identity: String
            if rawBundle.isEmpty {
                guard pid > 0 else { continue }
                identity = "pid:\(pid)"
            } else {
                // Collapse a browser's many helpers into one entry.
                identity = rawBundle
                    .replacingOccurrences(of: ".helper", with: "")
                    .replacingOccurrences(of: ".Helper", with: "")
            }

            guard !seen.contains(identity) else { continue }

            // Core Audio lists every client, most of which are system daemons
            // nobody wants a volume slider for. Show real applications — the
            // ones with a Dock presence — plus anything actually making sound,
            // which keeps command line players like afplay visible.
            let isRealApp = pid > 0
                && NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular
            guard isRealApp || playing else { continue }

            seen.insert(identity)

            result.append(AudioProcess(id: object, bundleID: identity, pid: pid, isPlaying: playing))
        }

        return result.sorted { left, right in
            left.isPlaying == right.isPlaying ? left.name < right.name : left.isPlaying
        }
    }
}
