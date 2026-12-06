import Foundation

public enum ReplyDecodingError: Error, Equatable, Sendable {
    case tooShort(command: String, expected: Int, got: Int)
    case invalidClock(bytes: [UInt8])
}

/// The CarChip serial number, e.g. `N-0120-C`.
public struct SerialNumber: Hashable, Sendable, Codable, CustomStringConvertible {
    public var bytes: [UInt8]

    public init(bytes: [UInt8]) { self.bytes = Array(bytes.prefix(4)) }

    /// Formatted the way the Davis SDK does: letter, hex digits, letter.
    public var description: String {
        guard bytes.count == 4 else { return bytes.map { String(format: "%02x", $0) }.joined() }
        func ch(_ b: UInt8) -> String { (0x20...0x7e).contains(b) ? String(UnicodeScalar(b)) : "?" }
        return "\(ch(bytes[0]))-\(String(format: "%02X%02X", bytes[1], bytes[2]))-\(ch(bytes[3]))"
    }
}

/// Reply to `serialNumberAndTime` (02).
public struct ClockReading: Hashable, Sendable, Codable {
    public var serialNumber: SerialNumber
    /// Clock value the device resumed from at power-up.
    public var clockAtPowerUp: DeviceTimestamp
    /// Seconds counted since power-up.
    public var secondsSincePowerUp: Int

    /// The device's current time: clock at power-up plus seconds since.
    public var deviceNow: DeviceTimestamp { clockAtPowerUp.adding(seconds: secondsSincePowerUp) }

    public init(payload p: [UInt8]) throws {
        guard p.count >= 13 else { throw ReplyDecodingError.tooShort(command: "02", expected: 13, got: p.count) }
        serialNumber = SerialNumber(bytes: Array(p[0..<4]))
        secondsSincePowerUp = Int(p[4]) | Int(p[5]) << 8
        guard let t = DeviceTimestamp(bcd: p[6..<13]) else { throw ReplyDecodingError.invalidClock(bytes: Array(p[6..<13])) }
        clockAtPowerUp = t
    }
}

/// Reply to `memoryInformation` (18).
public struct MemoryInfo: Hashable, Sendable, Codable {
    public var pageSize: Int
    public var totalPages: Int
    public var usedPages: Int

    public var totalBytes: Int { pageSize * totalPages }
    public var usedBytes: Int { pageSize * usedPages }

    public init(payload p: [UInt8]) throws {
        guard p.count >= 6 else { throw ReplyDecodingError.tooShort(command: "18", expected: 6, got: p.count) }
        pageSize = Int(p[0]) | Int(p[1]) << 8
        totalPages = Int(p[2]) | Int(p[3]) << 8
        usedPages = Int(p[4]) | Int(p[5]) << 8
    }
}

/// Reply to `identity` (15).
public struct IdentityInfo: Hashable, Sendable, Codable {
    public var serialNumber: SerialNumber
    /// Firmware, bootware and hardware version bytes. Exact field mapping not yet confirmed (PROTOCOL.md §5).
    public var versionBytes: [UInt8]
    /// Product (model) number, e.g. "8226".
    public var productNumber: String

    public init(payload p: [UInt8]) throws {
        guard p.count >= 16 else { throw ReplyDecodingError.tooShort(command: "15", expected: 16, got: p.count) }
        serialNumber = SerialNumber(bytes: Array(p[0..<4]))
        versionBytes = Array(p[4..<12])
        let digits = p[12..<15].map { String(format: "%02X", $0) }.joined()   // BCD
        var trimmed = String(digits.drop { $0 == "0" })
        if trimmed.isEmpty { trimmed = "0" }
        if p[15] != 0xff && p[15] != 0x20 && (0x21...0x7e).contains(p[15]) {
            trimmed += String(UnicodeScalar(p[15]))
        }
        productNumber = trimmed
    }

    /// Model name for known product numbers.
    public var modelName: String? { IdentityInfo.models[productNumber] }

    /// Only entries confirmed from Davis documentation or a real unit.
    static let models: [String: String] = [
        "8226": "CarChip Pro",
        "8246": "CarChip Fleet Pro",
    ]
}
