import Foundation
import Darwin
import SMCKit

public struct FanControlStatus: Sendable, Equatable {
    public let actualRPM: Double
    public let currentFloor: Double
    public let stockMinimum: Double
    public let maximum: Double
    public let mode: FanMode

    /// How hard the fan is working, for the meter.
    public var loadFraction: Double {
        let span = maximum - stockMinimum
        guard span > 0 else { return 0 }
        return min(max((actualRPM - stockMinimum) / span, 0), 1)
    }
}

/// Talks to the privileged fan helper over its Unix socket.
///
/// The connection is held open for as long as a raised floor is wanted, because
/// the helper treats a disconnect as "release the floor". That is the safety
/// model, not an accident: if Friday crashes, the fan goes back to its stock
/// curve without anyone having to clean up.
public final class FanClient: @unchecked Sendable {
    public static let defaultSocketPath = "/var/run/com.kirtan.friday.fan.sock"

    /// Overridable so the protocol can be exercised against a dry-run helper.
    private let socketPath: String

    private var descriptor: Int32 = -1
    private let lock = NSLock()

    public init(socketPath: String = FanClient.defaultSocketPath) {
        self.socketPath = socketPath
    }

    deinit { disconnect() }

    /// Whether the helper is installed and listening at all.
    public static var isHelperInstalled: Bool {
        FileManager.default.fileExists(atPath: defaultSocketPath)
    }

    public var isConnected: Bool {
        lock.lock()
        defer { lock.unlock() }
        return descriptor >= 0
    }

    @discardableResult
    public func connect() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return connectLocked()
    }

    private func connectLocked() -> Bool {
        if descriptor >= 0 { return true }
        guard FileManager.default.fileExists(atPath: socketPath) else { return false }

        // sun_path is 104 bytes; a longer path would be silently truncated and
        // connect to the wrong place.
        guard socketPath.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path) else {
            return false
        }

        let handle = socket(AF_UNIX, SOCK_STREAM, 0)
        guard handle >= 0 else { return false }

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        // Read the capacity before sun_path is exclusively borrowed below.
        let pathCapacity = MemoryLayout.size(ofValue: address.sun_path)
        withUnsafeMutablePointer(to: &address.sun_path) { pointer in
            pointer.withMemoryRebound(
                to: CChar.self,
                capacity: pathCapacity
            ) { path in
                _ = strlcpy(path, socketPath, pathCapacity)
            }
        }

        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                Darwin.connect(handle, generic, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            close(handle)
            return false
        }

        // Never let a wedged helper hang the UI thread.
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(handle, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(handle, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        descriptor = handle
        return true
    }

    public func disconnect() {
        lock.lock()
        defer { lock.unlock() }
        guard descriptor >= 0 else { return }
        close(descriptor)
        descriptor = -1
    }

    // MARK: Commands

    public func status() -> FanControlStatus? {
        guard let reply = send("STATUS"), reply.hasPrefix("OK ") else { return nil }

        var fields: [String: Double] = [:]
        var mode: FanMode = .auto
        for pair in reply.dropFirst(3).split(separator: " ") {
            let halves = pair.split(separator: "=")
            guard halves.count == 2 else { continue }
            if halves[0] == "mode" {
                mode = FanMode(rawValue: String(halves[1])) ?? .auto
                continue
            }
            guard let value = Double(halves[1]) else { continue }
            fields[String(halves[0])] = value
        }

        guard let actual = fields["actual"], let floor = fields["floor"],
              let stock = fields["stock"], let max = fields["max"] else { return nil }

        return FanControlStatus(
            actualRPM: actual,
            currentFloor: floor,
            stockMinimum: stock,
            maximum: max,
            mode: mode
        )
    }

    /// The installed helper's protocol version.
    ///
    /// A helper predating this command answers "ERR unknown command", which is
    /// itself the answer: it is old. Returns nil when nothing replies at all.
    public func version() -> Int? {
        guard let reply = send("VERSION"), reply.hasPrefix("OK ") else { return nil }
        for pair in reply.dropFirst(3).split(separator: " ") {
            let halves = pair.split(separator: "=")
            if halves.count == 2, halves[0] == "version" { return Int(halves[1]) }
        }
        return nil
    }

    /// True when the helper is installed but older than this build expects.
    public func isOutdated() -> Bool {
        guard isConnected || connect() else { return false }
        return (version() ?? 0) < FanHelperProtocol.version
    }

    @discardableResult
    public func setMode(_ mode: FanMode) -> Bool {
        send("MODE \(mode.rawValue)")?.hasPrefix("OK") ?? false
    }

    @discardableResult
    public func reset() -> Bool {
        send("RESET")?.hasPrefix("OK") ?? false
    }

    private func send(_ command: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard connectLocked() else { return nil }

        var payload = command + "\n"
        let written = payload.withUTF8 { bytes in
            write(descriptor, bytes.baseAddress, bytes.count)
        }
        guard written > 0 else {
            dropConnectionLocked()
            return nil
        }

        var buffer = [UInt8](repeating: 0, count: 512)
        let count = read(descriptor, &buffer, buffer.count)
        guard count > 0 else {
            dropConnectionLocked()
            return nil
        }

        let reply = String(decoding: buffer[0..<count], as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Close after each command rather than holding the socket open. The
        // helper serves one client at a time, so a connection left open — or
        // left half-open by an app restart — stops it serving anyone else.
        dropConnectionLocked()
        return reply
    }

    private func dropConnectionLocked() {
        guard descriptor >= 0 else { return }
        close(descriptor)
        descriptor = -1
    }
}
