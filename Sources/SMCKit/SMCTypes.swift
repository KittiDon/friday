import Foundation

/// A four-character SMC key such as `TC0P` or `F0Ac`.
///
/// The SMC addresses everything by these codes, packed into a big-endian `UInt32`.
public struct SMCKey: Hashable, CustomStringConvertible, Sendable {
    public let code: UInt32

    public init(code: UInt32) { self.code = code }

    public init?(_ string: String) {
        let bytes = Array(string.utf8)
        guard bytes.count == 4 else { return nil }
        var packed: UInt32 = 0
        for byte in bytes { packed = (packed << 8) | UInt32(byte) }
        self.code = packed
    }

    public var description: String {
        let bytes = [
            UInt8(truncatingIfNeeded: code >> 24),
            UInt8(truncatingIfNeeded: code >> 16),
            UInt8(truncatingIfNeeded: code >> 8),
            UInt8(truncatingIfNeeded: code)
        ]
        return String(decoding: bytes, as: UTF8.self)
    }
}

/// How the SMC encodes the bytes behind a key.
///
/// The controller reports the type itself, so Friday decodes what the hardware
/// says it has rather than guessing from the Mac's model identifier.
public enum SMCDataType: String, Sendable {
    case uint8  = "ui8 "
    case uint16 = "ui16"
    case uint32 = "ui32"
    case sint8  = "si8 "
    case sint16 = "si16"
    case float32 = "flt "
    /// Signed fixed point, 7 integer bits and 8 fractional. Intel temperatures.
    case sp78   = "sp78"
    /// Unsigned fixed point, 14 integer bits and 2 fractional. Fan RPM.
    case fpe2   = "fpe2"
    case flag   = "flag"
}

/// A key as the SMC describes it, before its bytes are read.
public struct SMCKeyInfo: Sendable {
    public let key: SMCKey
    public let dataSize: UInt32
    public let rawType: String
    /// Raw attribute byte. 0x80 marks readable, 0x40 writable — confirmed on
    /// this hardware: the fan's settable keys report 0xc0/0xd0 while actual RPM
    /// and fan count, which are measurements, report 0x90/0x80.
    public let attributes: UInt8

    public var type: SMCDataType? { SMCDataType(rawValue: rawType) }
    public var isReadable: Bool { attributes & 0x80 != 0 }
    public var isWritable: Bool { attributes & 0x40 != 0 }
}

public enum SMCError: Error, CustomStringConvertible {
    case serviceNotFound
    case openFailed(kern_return_t)
    case notConnected
    case callFailed(key: String, kern_return_t)
    case smcRejected(key: String, result: UInt8)
    case unsupportedType(key: String, type: String)
    case structLayoutMismatch(Int)

    public var description: String {
        switch self {
        case .serviceNotFound:
            return "AppleSMC service not found"
        case .openFailed(let kr):
            return "IOServiceOpen failed (0x\(String(kr, radix: 16)))"
        case .notConnected:
            return "SMC connection is closed"
        case .callFailed(let key, let kr):
            return "SMC call for \(key) failed (0x\(String(kr, radix: 16)))"
        case .smcRejected(let key, let result):
            // 0x84 is the SMC's "no such key" reply, by far the most common.
            let hint = result == 0x84 ? " (key not present on this Mac)" : ""
            return "SMC rejected \(key) with result 0x\(String(result, radix: 16))\(hint)"
        case .unsupportedType(let key, let type):
            return "SMC key \(key) has unsupported type '\(type)'"
        case .structLayoutMismatch(let size):
            return "SMCParamStruct is \(size) bytes, expected 80 — refusing to talk to the SMC"
        }
    }
}
