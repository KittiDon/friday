import Foundation
import IOKit

// MARK: - Wire format
//
// AppleSMC expects an 80-byte C struct. Swift lays out *nested* structs more
// tightly than C does — it reuses an inner struct's trailing padding, which
// silently loses 4 bytes and produces a 76-byte struct the SMC will not accept.
//
// So the layout is flattened here with explicit padding fields, giving a shape
// that matches the C definition byte for byte. Offsets are noted per field;
// `SMCConnection.open` verifies the total before any call is made.

struct SMCParamStruct {
    var key: UInt32 = 0                     // 0

    var versMajor: UInt8 = 0                // 4
    var versMinor: UInt8 = 0                // 5
    var versBuild: UInt8 = 0                // 6
    var versReserved: UInt8 = 0             // 7
    var versRelease: UInt16 = 0             // 8
    private var _pad0: UInt16 = 0           // 10 — aligns pLimitData to 4

    var pLimitVersion: UInt16 = 0           // 12
    var pLimitLength: UInt16 = 0            // 14
    var pLimitCPU: UInt32 = 0               // 16
    var pLimitGPU: UInt32 = 0               // 20
    var pLimitMem: UInt32 = 0               // 24

    var keyInfoDataSize: UInt32 = 0         // 28
    var keyInfoDataType: UInt32 = 0         // 32
    var keyInfoDataAttributes: UInt8 = 0    // 36
    private var _pad1: UInt8 = 0            // 37 — keyInfo's own trailing padding
    private var _pad2: UInt8 = 0            // 38
    private var _pad3: UInt8 = 0            // 39

    var result: UInt8 = 0                   // 40
    var status: UInt8 = 0                   // 41
    var data8: UInt8 = 0                    // 42
    private var _pad4: UInt8 = 0            // 43 — aligns data32 to 4

    var data32: UInt32 = 0                  // 44

    var bytes: SMCBytes32 = (               // 48 ..< 80
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    )
}

typealias SMCBytes32 = (
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
)

private enum SMCSelector {
    static let handleYPCEvent: UInt32 = 2
}

private enum SMCCommand {
    static let readBytes: UInt8 = 5
    static let writeBytes: UInt8 = 6
    static let readIndex: UInt8 = 8
    static let readKeyInfo: UInt8 = 9
}

/// An open connection to the Mac's System Management Controller.
///
/// Intel Macs expose temperatures, fan speeds and power figures here. Reads are
/// unprivileged; writes are not, which is why fan control lives in a separate
/// root helper rather than in this process.
public final class SMCConnection {
    private var connection: io_connect_t = 0
    private var keyInfoCache: [SMCKey: SMCKeyInfo] = [:]
    private let lock = NSLock()

    public init() {}

    deinit { close() }

    // MARK: Lifecycle

    public func open() throws {
        let size = MemoryLayout<SMCParamStruct>.stride
        guard size == 80 else { throw SMCError.structLayoutMismatch(size) }

        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { throw SMCError.serviceNotFound }
        defer { IOObjectRelease(service) }

        var conn: io_connect_t = 0
        let result = IOServiceOpen(service, mach_task_self_, 0, &conn)
        guard result == kIOReturnSuccess else { throw SMCError.openFailed(result) }
        connection = conn
    }

    public func close() {
        guard connection != 0 else { return }
        IOServiceClose(connection)
        connection = 0
    }

    public var isOpen: Bool { connection != 0 }

    // MARK: Transport

    private func call(_ input: SMCParamStruct) throws -> SMCParamStruct {
        guard connection != 0 else { throw SMCError.notConnected }

        var input = input
        var output = SMCParamStruct()
        var outputSize = MemoryLayout<SMCParamStruct>.stride

        let result = IOConnectCallStructMethod(
            connection,
            SMCSelector.handleYPCEvent,
            &input,
            MemoryLayout<SMCParamStruct>.stride,
            &output,
            &outputSize
        )

        let keyName = SMCKey(code: input.key).description
        guard result == kIOReturnSuccess else {
            throw SMCError.callFailed(key: keyName, result)
        }
        guard output.result == 0 else {
            throw SMCError.smcRejected(key: keyName, result: output.result)
        }
        return output
    }

    // MARK: Key discovery

    /// Describes a key, caching the answer — key metadata never changes at runtime.
    public func keyInfo(for key: SMCKey) throws -> SMCKeyInfo {
        lock.lock()
        if let cached = keyInfoCache[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        var input = SMCParamStruct()
        input.key = key.code
        input.data8 = SMCCommand.readKeyInfo

        let output = try call(input)
        let info = SMCKeyInfo(
            key: key,
            dataSize: output.keyInfoDataSize,
            rawType: SMCKey(code: output.keyInfoDataType).description,
            attributes: output.keyInfoDataAttributes
        )

        lock.lock()
        keyInfoCache[key] = info
        lock.unlock()
        return info
    }

    /// Total number of keys this SMC exposes, read from the `#KEY` pseudo-key.
    public func keyCount() throws -> UInt32 {
        guard let countKey = SMCKey("#KEY") else { return 0 }
        let bytes = try readBytes(countKey)
        guard bytes.count >= 4 else { return 0 }
        return (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16)
             | (UInt32(bytes[2]) << 8)  | UInt32(bytes[3])
    }

    /// Every key the SMC advertises, discovered by index.
    ///
    /// Enumerating beats hardcoding a per-model table: this Mac reports exactly
    /// what it has, and the same code works on any other Intel Mac unchanged.
    public func allKeys() throws -> [SMCKey] {
        let count = try keyCount()
        var keys: [SMCKey] = []
        keys.reserveCapacity(Int(count))

        for index in 0..<count {
            var input = SMCParamStruct()
            input.data8 = SMCCommand.readIndex
            input.data32 = index
            // A single bad index should not abandon the whole enumeration.
            guard let output = try? call(input), output.key != 0 else { continue }
            keys.append(SMCKey(code: output.key))
        }
        return keys
    }

    // MARK: Reading

    public func readBytes(_ key: SMCKey) throws -> [UInt8] {
        let info = try keyInfo(for: key)
        return try readBytes(key, size: info.dataSize)
    }

    private func readBytes(_ key: SMCKey, size: UInt32) throws -> [UInt8] {
        var input = SMCParamStruct()
        input.key = key.code
        input.keyInfoDataSize = size
        input.data8 = SMCCommand.readBytes

        let output = try call(input)
        return withUnsafeBytes(of: output.bytes) { raw in
            Array(raw.prefix(Int(min(size, 32))))
        }
    }

    /// Reads a key and decodes it using the type the SMC reports for it.
    public func readValue(_ key: SMCKey) throws -> Double {
        let info = try keyInfo(for: key)
        let bytes = try readBytes(key, size: info.dataSize)
        guard let value = SMCDecoder.decode(bytes: bytes, info: info) else {
            throw SMCError.unsupportedType(key: key.description, type: info.rawType)
        }
        return value
    }

    /// Convenience for callers that would rather get `nil` than handle an error,
    /// which is most of them — an absent key is normal, not exceptional.
    public func value(_ keyName: String) -> Double? {
        guard let key = SMCKey(keyName) else { return nil }
        return try? readValue(key)
    }
}

// MARK: - Decoding

public enum SMCDecoder {
    /// Turns raw SMC bytes into a number, honouring the controller's own type tag.
    public static func decode(bytes: [UInt8], info: SMCKeyInfo) -> Double? {
        guard !bytes.isEmpty else { return nil }

        switch info.type {
        case .uint8, .flag:
            return Double(bytes[0])

        case .sint8:
            return Double(Int8(bitPattern: bytes[0]))

        case .uint16:
            guard bytes.count >= 2 else { return nil }
            return Double(beUInt16(bytes))

        case .sint16:
            guard bytes.count >= 2 else { return nil }
            return Double(Int16(bitPattern: beUInt16(bytes)))

        case .uint32:
            guard bytes.count >= 4 else { return nil }
            let raw = (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16)
                    | (UInt32(bytes[2]) << 8)  | UInt32(bytes[3])
            return Double(raw)

        case .sp78:
            // Signed 7.8 fixed point: the low byte is 1/256ths of a degree.
            guard bytes.count >= 2 else { return nil }
            return Double(Int16(bitPattern: beUInt16(bytes))) / 256.0

        case .fpe2:
            // Unsigned 14.2 fixed point, used for fan RPM.
            guard bytes.count >= 2 else { return nil }
            return Double(beUInt16(bytes)) / 4.0

        case .float32:
            guard bytes.count >= 4 else { return nil }
            // `flt ` arrives little-endian, unlike everything else here.
            let raw = UInt32(bytes[0]) | (UInt32(bytes[1]) << 8)
                    | (UInt32(bytes[2]) << 16) | (UInt32(bytes[3]) << 24)
            return Double(Float(bitPattern: raw))

        case .none:
            return nil
        }
    }

    private static func beUInt16(_ bytes: [UInt8]) -> UInt16 {
        (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
    }
}

// MARK: - Writing

extension SMCConnection {
    /// Writes raw bytes to a key.
    ///
    /// Requires root. Nothing in the main Friday app calls this — writes happen
    /// only in the fan helper, which runs as a separate privileged process.
    public func writeBytes(_ key: SMCKey, bytes: [UInt8]) throws {
        let info = try keyInfo(for: key)

        var input = SMCParamStruct()
        input.key = key.code
        input.keyInfoDataSize = info.dataSize
        input.data8 = SMCCommand.writeBytes

        let count = Int(min(info.dataSize, 32))
        withUnsafeMutableBytes(of: &input.bytes) { raw in
            for index in 0..<count {
                raw[index] = index < bytes.count ? bytes[index] : 0
            }
        }

        _ = try call(input)
    }

    /// Encodes a number using the key's declared SMC type, then writes it.
    public func writeValue(_ key: SMCKey, value: Double) throws {
        let info = try keyInfo(for: key)
        guard let bytes = SMCEncoder.encode(value: value, info: info) else {
            throw SMCError.unsupportedType(key: key.description, type: info.rawType)
        }
        try writeBytes(key, bytes: bytes)
    }
}

public enum SMCEncoder {
    /// The inverse of `SMCDecoder.decode`, for the few types Friday ever writes.
    public static func encode(value: Double, info: SMCKeyInfo) -> [UInt8]? {
        switch info.type {
        case .fpe2:
            // Unsigned 14.2 fixed point. Fan RPM lives here.
            let raw = UInt16(max(0, min(value * 4, Double(UInt16.max))))
            return [UInt8(raw >> 8), UInt8(raw & 0xFF)]

        case .sp78:
            let raw = Int16(max(Double(Int16.min), min(value * 256, Double(Int16.max))))
            let bits = UInt16(bitPattern: raw)
            return [UInt8(bits >> 8), UInt8(bits & 0xFF)]

        case .uint8, .flag:
            return [UInt8(max(0, min(value, 255)))]

        case .uint16:
            let raw = UInt16(max(0, min(value, Double(UInt16.max))))
            return [UInt8(raw >> 8), UInt8(raw & 0xFF)]

        case .uint32:
            let raw = UInt32(max(0, min(value, Double(UInt32.max))))
            return [
                UInt8(truncatingIfNeeded: raw >> 24),
                UInt8(truncatingIfNeeded: raw >> 16),
                UInt8(truncatingIfNeeded: raw >> 8),
                UInt8(truncatingIfNeeded: raw)
            ]

        case .float32:
            let bits = Float(value).bitPattern
            return [
                UInt8(truncatingIfNeeded: bits),
                UInt8(truncatingIfNeeded: bits >> 8),
                UInt8(truncatingIfNeeded: bits >> 16),
                UInt8(truncatingIfNeeded: bits >> 24)
            ]

        case .sint8, .sint16, .none:
            return nil
        }
    }
}
