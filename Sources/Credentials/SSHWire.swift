import Foundation

/// Reads SSH's wire form (RFC 4251, section 5): big-endian numbers, and strings with their length before them.
struct SSHReader {
    private let bytes: [UInt8]
    private(set) var offset = 0

    init(_ data: Data) {
        bytes = Array(data)
    }

    var atEnd: Bool { offset >= bytes.count }

    mutating func uint32() throws -> UInt32 {
        guard offset + 4 <= bytes.count else { throw CredentialError.unreadable("It ended in the middle of a number.") }
        defer { offset += 4 }
        return bytes[offset..<offset + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }

    mutating func uint64() throws -> UInt64 {
        let high = try uint32()
        let low = try uint32()
        return UInt64(high) << 32 | UInt64(low)
    }

    mutating func data() throws -> Data {
        let count = Int(try uint32())
        guard offset + count <= bytes.count else { throw CredentialError.unreadable("It ended in the middle of a string.") }
        defer { offset += count }
        return Data(bytes[offset..<offset + count])
    }

    mutating func string() throws -> String {
        String(decoding: try data(), as: UTF8.self)
    }

    mutating func raw(_ count: Int) throws -> Data {
        guard offset + count <= bytes.count else { throw CredentialError.unreadable("It ended too soon.") }
        defer { offset += count }
        return Data(bytes[offset..<offset + count])
    }
}

/// Writes SSH's wire form.
struct SSHWriter {
    private(set) var data = Data()

    mutating func uint32(_ value: UInt32) {
        data.append(contentsOf: [UInt8(value >> 24), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)])
    }

    mutating func string(_ value: Data) {
        uint32(UInt32(value.count))
        data.append(value)
    }

    mutating func string(_ value: String) {
        string(Data(value.utf8))
    }

    /// A positive number, as `mpint`: big-endian, without leading zeros, with a zero before a high bit.
    mutating func mpint(_ magnitude: Data) {
        var bytes = Array(magnitude.drop { $0 == 0 })
        if let first = bytes.first, first & 0x80 != 0 { bytes.insert(0, at: 0) }
        string(Data(bytes))
    }

    mutating func raw(_ value: Data) {
        data.append(value)
    }
}

/// Why a credential or its key couldn't be used.
public enum CredentialError: Error, Equatable, LocalizedError {
    /// The file isn't what it should be.
    case unreadable(String)
    /// The key can't sign: it isn't there, or isn't a kind Synesthesia can use.
    case cannotSign(String)

    public var errorDescription: String? {
        switch self {
        case .unreadable(let reason), .cannotSign(let reason): reason
        }
    }
}
