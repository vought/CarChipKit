import Foundation

/// The CarChip's recording configuration: speed bands, event thresholds and the five
/// sampling slots. Decoded from the `01` reply (25 bytes, firmware 3.x) and, in the same
/// byte layout, from the Speed bands (`30`) and Selected parameters (`31`) log records.
/// See Docs/PROTOCOL.md "01: configuration". Verified against a CarChip Pro, firmware 3.21, 2026-11-26.
public struct Configuration: Hashable, Sendable, Codable {
    /// Speed band thresholds and driving-event thresholds (8 bytes).
    public var thresholds: Thresholds
    /// Slot 1 is always vehicle speed; slots 2–5 are the selectable parameters (10 bytes).
    public var slots: [Slot]
    /// System status byte; bit 0 = "clear check-engine light" armed (per the SDK).
    public var systemStatus: UInt8?
    /// Firmware bytes at the start of the `01` reply (e.g. 03 15 04), when read from the device.
    public var firmwareBytes: [UInt8]?

    public struct Thresholds: Hashable, Sendable, Codable {
        /// Three speed-band thresholds, mph.
        public var speedBandsMPH: [Int]
        /// Deceleration thresholds, m/s² (positive numbers).
        public var hardBraking: Double
        public var extremeBraking: Double
        /// Acceleration thresholds, m/s².
        public var hardAcceleration: Double
        public var extremeAcceleration: Double
        /// Byte 5 of the block; meaning unknown (0 on the test unit).
        public var unknownByte: UInt8

        /// One raw unit is 1 km/h per second.
        static let unit = 1000.0 / 3600.0

        /// Decodes the 8-byte block: 3 speed bands, extreme brake, hard brake, ?, hard accel, extreme accel.
        public init?(bytes b: [UInt8]) {
            guard b.count >= 8 else { return nil }
            speedBandsMPH = b[0..<3].map(Int.init)
            extremeBraking = Double(257 - Int(b[3])) * Thresholds.unit
            hardBraking = Double(257 - Int(b[4])) * Thresholds.unit
            unknownByte = b[5]
            hardAcceleration = Double(b[6]) * Thresholds.unit
            extremeAcceleration = Double(b[7]) * Thresholds.unit
        }

        /// In g, for display.
        public static func g(_ mps2: Double) -> Double { mps2 / 9.80665 }
    }

    public struct Slot: Hashable, Sendable, Codable {
        /// OBD-II PID being sampled (0x0D = vehicle speed).
        public var pid: UInt8
        /// Raw interval byte: low 5 bits × 5 s; bit 5 (0x20) = 1-second logging (used for speed).
        public var intervalByte: UInt8

        public init(pid: UInt8, intervalByte: UInt8) {
            self.pid = pid
            self.intervalByte = intervalByte
        }

        /// Sampling interval in seconds, as interpreted from the drive data.
        public var intervalSeconds: Int {
            if intervalByte & 0x20 != 0 { return 1 }
            return Int(intervalByte & 0x1f) * 5
        }

        public var name: String { OBDReading(pid: pid, data: []).name }
    }

    /// Decodes the 10-byte slot block: 5 PIDs then 5 interval bytes.
    public static func slots(bytes b: [UInt8]) -> [Slot]? {
        guard b.count >= 10 else { return nil }
        return (0..<5).map { Slot(pid: b[$0], intervalByte: b[5 + $0]) }
    }

    public init(thresholds: Thresholds, slots: [Slot], systemStatus: UInt8? = nil, firmwareBytes: [UInt8]? = nil) {
        self.thresholds = thresholds
        self.slots = slots
        self.systemStatus = systemStatus
        self.firmwareBytes = firmwareBytes
    }

    /// Decodes the 25-byte `01` reply.
    public init(payload p: [UInt8]) throws {
        guard p.count >= 25, let t = Thresholds(bytes: Array(p[7..<15])), let s = Configuration.slots(bytes: Array(p[15..<25])) else {
            throw ReplyDecodingError.tooShort(command: "01", expected: 25, got: p.count)
        }
        self.init(thresholds: t, slots: s, systemStatus: p[6], firmwareBytes: Array(p[2..<5]))
    }
}

extension ReadCommand {
    /// Recording configuration (25 bytes). Verified on firmware 3.21; the SDK uses a
    /// different reader for firmware below 2.18, so older units may differ.
    public static let configuration = ReadCommand.make(code: 0x01, maxLength: 25, name: "configuration")
}
