import Foundation

/// Event code in a `1x` record. Unknown codes are kept, not rejected.
public struct EventCode: RawRepresentable, Hashable, Sendable, Codable, CustomStringConvertible {
    public var rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let powerUp = EventCode(rawValue: 0x10)
    public static let brownout = EventCode(rawValue: 0x11)
    public static let powerDown = EventCode(rawValue: 0x12)
    public static let wakeUp = EventCode(rawValue: 0x13)
    public static let busCAN = EventCode(rawValue: 0x19)
    public static let busPWM = EventCode(rawValue: 0x20)
    public static let busVPW = EventCode(rawValue: 0x21)
    public static let busISO = EventCode(rawValue: 0x22)
    public static let busKWP = EventCode(rawValue: 0x23)
    public static let linkRS232 = EventCode(rawValue: 0x24)
    public static let linkUSB = EventCode(rawValue: 0x25)
    public static let tripStart = EventCode(rawValue: 0x30)
    public static let tripEnd = EventCode(rawValue: 0x40)
    public static let clockSet = EventCode(rawValue: 0x50)
    public static let clockRollover = EventCode(rawValue: 0x60)
    public static let timestamp = EventCode(rawValue: 0x70)
    public static let dtcOverflow = EventCode(rawValue: 0x80)
    public static let dtcCleared = EventCode(rawValue: 0x81)
    public static let configurationAltered = EventCode(rawValue: 0x90)

    /// Names from Docs/PROTOCOL.md §6. nil for codes not yet known.
    public var name: String? {
        switch rawValue {
        case 0x10: "Power up"
        case 0x11: "Brownout"
        case 0x12: "Power down"
        case 0x13: "Wake up"
        case 0x19: "Vehicle bus: CAN"
        case 0x20: "Vehicle bus: PWM"
        case 0x21: "Vehicle bus: VPW"
        case 0x22: "Vehicle bus: ISO"
        case 0x23: "Vehicle bus: KWP"
        case 0x24: "Link: RS232"
        case 0x25: "Link: USB"
        case 0x30: "Trip start"
        case 0x40: "Trip end"
        case 0x50: "Clock set"
        case 0x60: "Clock rollover"
        case 0x70: "Timestamp"
        case 0x80: "DTC overflow"
        case 0x81: "DTC cleared"
        case 0x90: "Configuration altered"
        case 0xe0...0xeb: "Error \(rawValue - 0xe0)"
        default: nil
        }
    }

    public var description: String { name ?? String(format: "Event %02x", rawValue) }
}

/// Status code in a `3x` record.
public struct StatusCode: RawRepresentable, Hashable, Sendable, Codable, CustomStringConvertible {
    public var rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let download = StatusCode(rawValue: 0x10)
    public static let clear = StatusCode(rawValue: 0x20)

    public var name: String? {
        switch rawValue {
        case 0x10: "Download"
        case 0x20: "Clear"
        case 0x30: "Speed bands"
        case 0x31: "Selected parameters"
        case 0x32: "EEPROM init"
        case 0x33: "Protocol"
        case 0x34: "Max speed"
        case 0x35: "Event speed"
        case 0x40, 0x41: "VIN"
        case 0x42: "OBD readiness code"
        case 0x43: "Status 1"
        case 0x60: "Power down (old style)"
        case 0x70: "Status"
        case 0x80: "Version"
        case 0x90: "Braking: extreme"
        case 0x91: "Braking: hard"
        case 0x92: "Cruise"
        case 0x93: "Acceleration: hard"
        case 0x94: "Acceleration: extreme"
        case 0x95: "Event marker"
        case 0x9a: "Bus type"
        case 0xa0: "Message transmitted"
        case 0xa1: "Message received"
        case 0xb0: "DTC record"
        case 0xb1: "DTC freeze-frame code"
        case 0xb2: "DTC freeze-frame data"
        case 0xe1: "Mode 1 supported parameters"
        case 0xe2: "Mode 2 supported parameters"
        case 0xe9: "Mode 9 supported parameters"
        default: nil
        }
    }

    public var description: String { name ?? String(format: "Status %02x", rawValue) }
}

/// One record from the log buffer. `header` and `data` are always the original bytes.
public struct LogRecord: Hashable, Sendable, Codable {
    public enum Kind: Hashable, Sendable, Codable {
        case event(code: EventCode, value: UInt16, time: DeviceTimestamp?)
        case status(code: StatusCode, data: [UInt8])
        /// `c1`: vehicle speed in km/h, one per second while driving.
        case speedSample(kmh: Int)
        /// `b2`/`b3`: one OBD-II parameter reading (`pid` + raw bytes, little-endian for 2-byte values).
        case obdSample(pid: UInt8, data: [UInt8])
        /// Not decoded yet, or not valid. Kept so nothing is lost.
        case unknown(reason: UnknownReason)
    }

    public enum UnknownReason: String, Hashable, Sendable, Codable {
        /// The SDK accepts this header, but we haven't seen or decoded its layout yet.
        case notYetDecoded
        /// The SDK treats this header as corrupt.
        case invalidHeader
        /// The record runs past the end of the buffer.
        case truncated
        /// The record is shorter than its kind needs.
        case malformed
    }

    /// Byte offset in the log buffer.
    public var offset: Int
    public var header: UInt8
    public var data: [UInt8]
    public var kind: Kind

    public var bytes: [UInt8] { [header] + data }
}

extension LogRecord: CustomStringConvertible {
    public var description: String {
        switch kind {
        case .event(let code, let value, let time):
            var s = code.description
            if let time { s += " @ \(time)" }
            if code == .timestamp || (value != 0 && time == nil) { s += " (value \(value))" }
            return s
        case .status(let code, let data):
            if (code.rawValue == 0x34 || code.rawValue == 0x35), let v = data.first { return "\(code) \(v) km/h" }
            if code.rawValue == 0x40 || code.rawValue == 0x41 {
                return "\(code) part \(code.rawValue - 0x3f): \(String(decoding: data, as: UTF8.self))"
            }
            return code.description
        case .speedSample(let kmh):
            return "Speed \(kmh) km/h"
        case .obdSample(let pid, let data):
            return OBDReading(pid: pid, data: data).description
        case .unknown(let reason):
            return String(format: "Unknown record %02x (%@)", header, reason.rawValue)
        }
    }
}
