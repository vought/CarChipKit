import Foundation

/// One OBD-II parameter reading from a `b2`/`b3` log record, decoded with the
/// standard SAE J1979 Mode 01 formulas. The CarChip stores 2-byte values little-endian
/// (verified for RPM); other 2-byte PIDs are assumed to follow the same order.
public struct OBDReading: Hashable, Sendable, CustomStringConvertible {
    public var pid: UInt8
    public var raw: [UInt8]

    public init(pid: UInt8, data: [UInt8]) {
        self.pid = pid
        self.raw = data
    }

    /// Name, unit and formula for each standard PID the CarChip can sample.
    public struct Definition: Sendable {
        public let name: String
        public let unit: String
        /// a = first OBD data byte, b = second (after undoing the CarChip's byte order).
        let value: @Sendable (_ a: Double, _ b: Double) -> Double?
    }

    public static let definitions: [UInt8: Definition] = {
        var d: [UInt8: Definition] = [
            0x03: .init(name: "Fuel system status", unit: "", value: { a, _ in a }),
            0x04: .init(name: "Engine load", unit: "%", value: { a, _ in a * 100 / 255 }),
            0x05: .init(name: "Coolant temperature", unit: "°C", value: { a, _ in a - 40 }),
            0x06: .init(name: "Short-term fuel trim, bank 1", unit: "%", value: { a, _ in (a - 128) * 100 / 128 }),
            0x07: .init(name: "Long-term fuel trim, bank 1", unit: "%", value: { a, _ in (a - 128) * 100 / 128 }),
            0x08: .init(name: "Short-term fuel trim, bank 2", unit: "%", value: { a, _ in (a - 128) * 100 / 128 }),
            0x09: .init(name: "Long-term fuel trim, bank 2", unit: "%", value: { a, _ in (a - 128) * 100 / 128 }),
            0x0a: .init(name: "Fuel pressure", unit: "kPa", value: { a, _ in a * 3 }),
            0x0b: .init(name: "Intake manifold pressure", unit: "kPa", value: { a, _ in a }),
            0x0c: .init(name: "Engine RPM", unit: "rpm", value: { a, b in (a * 256 + b) / 4 }),
            0x0d: .init(name: "Vehicle speed", unit: "km/h", value: { a, _ in a }),
            0x0e: .init(name: "Timing advance", unit: "°", value: { a, _ in a / 2 - 64 }),
            0x0f: .init(name: "Intake air temperature", unit: "°C", value: { a, _ in a - 40 }),
            0x10: .init(name: "Mass air flow", unit: "g/s", value: { a, b in (a * 256 + b) / 100 }),
            0x11: .init(name: "Throttle position", unit: "%", value: { a, _ in a * 100 / 255 }),
        ]
        // O2 sensors: A = voltage (A/200 V), B = short-term fuel trim. Bank 1 = 14–17, bank 2 = 18–1B.
        for (i, pid) in (0x14...0x1b).enumerated() {
            let name = "O2 sensor voltage, bank \(i / 4 + 1) sensor \(i % 4 + 1)"
            d[UInt8(pid)] = .init(name: name, unit: "V", value: { a, _ in a / 200 })
        }
        return d
    }()

    public enum Quantity: String, Sendable {
        case engineRPM, coolantTemperature, intakeAirTemperature, throttlePosition, vehicleSpeed, engineLoad
    }

    /// The quantities the trip charts and summaries use.
    public var quantity: Quantity? {
        switch pid {
        case 0x04: .engineLoad
        case 0x05: .coolantTemperature
        case 0x0c: .engineRPM
        case 0x0d: .vehicleSpeed
        case 0x0f: .intakeAirTemperature
        case 0x11: .throttlePosition
        default: nil
        }
    }

    public var definition: Definition? { OBDReading.definitions[pid] }

    /// OBD byte order (A, B): the CarChip stores two-byte values low byte first.
    private var ab: (Double, Double)? {
        switch raw.count {
        case 0: return nil
        case 1: return (Double(raw[0]), 0)
        default: return (Double(raw[1]), Double(raw[0]))
        }
    }

    /// Value in the definition's unit, or nil for unknown PIDs.
    public var value: Double? {
        guard let def = definition, let (a, b) = ab else { return nil }
        // Temperatures read raw 0 (−40 °C) when the engine is off: no reading, not a value.
        if (pid == 0x05 || pid == 0x0f) && a == 0 { return nil }
        // Single-byte PIDs store A only.
        return raw.count == 1 ? def.value(a, 0) : def.value(a, b)
    }

    public var unit: String { definition?.unit ?? "" }

    public var name: String { definition?.name ?? String(format: "PID %02X", pid) }

    public var description: String {
        if let value { return String(format: "%@ %.*f %@", name, unit == "V" ? 2 : 0, value, unit) }
        return "\(name) " + raw.map { String(format: "%02x", $0) }.joined(separator: " ")
    }
}
