/// A command that only reads from the CarChip. See Docs/PROTOCOL.md §5.
///
/// Write commands (set clock, configuration, clear logs, …) are deliberately not
/// expressible with this type; see `WriteCommandCodes`.
public struct ReadCommand: Hashable, Sendable, CustomStringConvertible {
    public enum Reply: Hashable, Sendable {
        /// One reply frame.
        case single(maxLength: Int)
        /// A stream of frames ended by a zero-length frame (log downloads).
        case stream
    }

    public let code: UInt8
    public let payload: [UInt8]
    public let replyCode: UInt8
    public let reply: Reply
    public let name: String

    private init(code: UInt8, payload: [UInt8] = [], replyCode: UInt8 = 0x0e, reply: Reply, name: String) {
        self.code = code
        self.payload = payload
        self.replyCode = replyCode
        self.reply = reply
        self.name = name
    }

    public var request: Frame { Frame(code: code, payload: payload) }
    public var description: String { "\(name) (\(String(code, radix: 16)))" }

    /// For single-reply read commands defined in other files of this module.
    static func make(code: UInt8, payload: [UInt8] = [], maxLength: Int, name: String) -> ReadCommand {
        ReadCommand(code: code, payload: payload, reply: .single(maxLength: maxLength), name: name)
    }

    /// Serial number and device clock. Verified.
    public static let serialNumberAndTime = ReadCommand(code: 0x02, reply: .single(maxLength: 13), name: "serial number and time")
    /// Serial, version bytes and product number. Verified.
    public static let identity = ReadCommand(code: 0x15, reply: .single(maxLength: 16), name: "identity")
    /// Page size, total and used pages. Verified.
    public static let memoryInformation = ReadCommand(code: 0x18, reply: .single(maxLength: 6), name: "memory information")
    /// Main log buffer. Verified. Note: the device appends a Download record when this runs.
    public static let downloadLog = ReadCommand(code: 0x03, reply: .stream, name: "download log")
    /// Secondary log areas. `.accident` verified (empty on the test unit).
    public static func downloadArea(_ area: LogArea) -> ReadCommand {
        ReadCommand(code: 0x06, payload: [area.rawValue], reply: .stream, name: "download area \(area.rawValue)")
    }

    // One-byte settings (verified 2026-11-26; meanings from the SDK docs).
    /// 1 = LED in "diagnostic" mode (blinks show status), 0 = disabled.
    public static let ledEnabled = ReadCommand(code: 0x17, reply: .single(maxLength: 1), name: "LED mode")
    /// 1 = alarm on (alarm models only).
    public static let beepEnabled = ReadCommand(code: 0x1f, reply: .single(maxLength: 1), name: "alarm")
    /// 1 = read the vehicle's VIN before each trip.
    public static let vinModeEnabled = ReadCommand(code: 0x21, reply: .single(maxLength: 1), name: "VIN mode")
    /// "Anomalous vehicle" number; 0 = normal.
    public static let carType = ReadCommand(code: 0x1d, reply: .single(maxLength: 1), name: "car type")
    /// 1 = the CarChip detected an anomalous vehicle.
    public static let troubleByte = ReadCommand(code: 0x20, reply: .single(maxLength: 1), name: "trouble byte")
}

/// The device's one-byte settings.
public struct DeviceSettings: Hashable, Sendable, Codable {
    public var ledEnabled: Bool
    public var alarmEnabled: Bool
    public var vinModeEnabled: Bool
    public var carType: Int
    public var anomalousVehicleDetected: Bool
}

/// Secondary log areas read with command `06`.
public enum LogArea: UInt8, Sendable, Codable, CaseIterable {
    /// Replied with code `10` and no data on the test unit; meaning unknown.
    case area0 = 0x00
    /// Accident log, per the SDK.
    case accident = 0x02
}

/// Command codes that change the device. The session refuses to send these
/// through the read path, as a guard against typos and future mistakes.
public enum WriteCommandCodes {
    public static let all: Set<UInt8> = [
        0x08, // clear trouble codes
        0x09, // configuration write
        0x0a, // set time
        0x0b, // clear logs
        0x0d, // used by config read and write with a payload; meaning unknown
        0x13, // clear accident logs
        0x16, // enable LED
        0x1a, // configuration write
        0x1c, // set car type
        0x1e, // enable beep
        0x22, // enable VIN mode
        0x24, // configuration write
        0x25, // set time (progressive)
    ]
}

/// A command that changes the device. Only sendable through `CarChipSession.unsafeWrite(_:)`,
/// which apps must call only after explicit user confirmation.
/// Only commands whose payload has been worked out and verified get a constructor here.
public struct WriteCommand: Hashable, Sendable, CustomStringConvertible {
    public let code: UInt8
    public let payload: [UInt8]
    public let replyCode: UInt8 = 0x0e
    public let name: String
    /// What the user should be told before confirming.
    public let effect: String
    /// How long to wait for the acknowledgement; nil uses the session default.
    /// (The SDK waits 5 s for setting changes.)
    public var timeout: Duration?

    /// Turns VIN mode on or off (command `22`, as the SDK's EnableVinMode).
    /// When on, the CarChip reads the vehicle's VIN before each trip and logs it.
    public static func setVINMode(_ enabled: Bool) -> WriteCommand {
        var c = WriteCommand(code: 0x22, payload: [enabled ? 1 : 0], name: "VIN mode \(enabled ? "on" : "off")",
                             effect: enabled
                                ? "Turns VIN mode on: the CarChip will read and log the vehicle's VIN before each trip. No data is erased."
                                : "Turns VIN mode off: trips will no longer include the VIN. No data is erased.")
        c.timeout = .seconds(5)
        return c
    }

    init(code: UInt8, payload: [UInt8], name: String, effect: String) {
        self.code = code; self.payload = payload; self.name = name; self.effect = effect
    }

    public var request: Frame { Frame(code: code, payload: payload) }
    public var description: String { "\(name) (\(String(code, radix: 16)))" }

    /// Sets the device clock (command `0a`, as the SDK's SetDateTime does).
    ///
    /// Payload: BCD seconds, minutes, hours, day, month, weekday (0, as the SDK sends), year − 2000, 0.
    /// The CarChip has no time zone, so pass the time you want it to show (normally local time).
    public static func setClock(to time: DeviceTimestamp) -> WriteCommand {
        WriteCommand(code: 0x0a, payload: time.setClockPayload, name: "set clock",
                     effect: "Sets the CarChip's clock to \(time). The device logs a clock change; no data is erased.")
    }
}
