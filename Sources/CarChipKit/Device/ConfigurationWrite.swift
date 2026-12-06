import Foundation

// Writing the recording configuration, as the Davis SDK does for firmware ≥ 2.18 (Docs/PROTOCOL.md):
//   1. `09` + 18 bytes = EEPROM 03–14 (speed bands, thresholds, slots, intervals) → empty ack
//   2. `0d 01 03 00 00 16 00 08` + 8 bytes = EEPROM 16–1d backup copy (km/h, 0.01 g, check byte) → empty ack
// Then read back with `01` and `0d` (read) and compare.

extension ReadCommand {
    /// Memory read (`0d`, read form only). Reads `length` (≤ 27) bytes at `address` in `space`.
    /// Spaces: 00 log memory, 01 program flash, 03 configuration EEPROM, 04 RAM, 05 clock.
    public static func memoryRead(space: UInt8, address: UInt16, length: UInt8) -> ReadCommand {
        precondition(length <= 27, "memory reads are at most 27 bytes")
        return ReadCommand.make(code: 0x0d, payload: [0x00, space, 0x00, 0x00, UInt8(address & 0xff), UInt8(address >> 8), length],
                                maxLength: Int(length), name: String(format: "memory read %02x:%04x", space, address))
    }

    /// True for the only `0d` form the read path may send: a 7-byte header whose first byte is 00 (read).
    var isMemoryRead: Bool { code == 0x0d && payload.count == 7 && payload[0] == 0x00 }
}

public enum ConfigurationError: Error, Equatable, Sendable, CustomStringConvertible {
    case invalid(String)
    case readBackMismatch(String)

    public var description: String {
        switch self {
        case .invalid(let s): return "Configuration not valid: \(s)"
        case .readBackMismatch(let s): return "The CarChip didn't store what was sent: \(s)"
        }
    }
}

extension Configuration {
    /// OBD-II PIDs the CarChip can sample in slots 2–5 (from the Davis SDK's parameter list).
    public static let selectablePIDs: [UInt8] = [
        0x0c, 0x11, 0x05, 0x0f, 0x04, 0x0b, 0x10, 0x0e, 0x0a, 0x03, 0x06, 0x08, 0x07, 0x09,
        0x14, 0x15, 0x16, 0x17, 0x18, 0x19, 0x1a, 0x1b,
    ]

    /// Interval bytes the library will write. 1/2/4/6/12 = 5/10/20/30/60 s under the
    /// "units of 5 s" reading of the first drive; still to be confirmed by a drive.
    public static let writableIntervalBytes: [UInt8] = [1, 2, 4, 6, 12]

    /// EEPROM 03–14 / the `09` payload.
    public func eepromBytes() throws -> [UInt8] {
        try validate()
        let t = thresholds
        func k(_ v: Double) -> Int { Int((v * 3.6).rounded()) }
        var b = t.speedBandsMPH.map { UInt8($0) }
        b.append(UInt8(truncatingIfNeeded: 1 - k(t.extremeBraking)))
        b.append(UInt8(truncatingIfNeeded: 1 - k(t.hardBraking)))
        b.append(t.unknownByte)
        b.append(UInt8(k(t.hardAcceleration)))
        b.append(UInt8(k(t.extremeAcceleration)))
        b += slots.map(\.pid)
        b += slots.map(\.intervalByte)
        return b
    }

    /// EEPROM 16–1d: the backup copy in km/h and hundredths of a g, then a check byte.
    public func backupBytes() throws -> [UInt8] {
        try validate()
        let t = thresholds
        func g100(_ v: Double) -> UInt8 { UInt8((v * 10.204081632653061).rounded()) }
        var b = t.speedBandsMPH.map { UInt8((Double($0) * 1.609).rounded()) }
        b += [g100(t.extremeBraking), g100(t.hardBraking), g100(t.hardAcceleration), g100(t.extremeAcceleration)]
        b.append(~b[6])
        return b
    }

    public func validate() throws {
        let t = thresholds
        guard t.speedBandsMPH.count == 3, t.speedBandsMPH.allSatisfy({ (5...150).contains($0) }),
              t.speedBandsMPH[0] < t.speedBandsMPH[1], t.speedBandsMPH[1] < t.speedBandsMPH[2] else {
            throw ConfigurationError.invalid("speed bands must be three increasing values from 5 to 150 mph")
        }
        let range = 0.5...15.0
        guard [t.hardBraking, t.extremeBraking, t.hardAcceleration, t.extremeAcceleration].allSatisfy(range.contains) else {
            throw ConfigurationError.invalid("thresholds must be between 0.5 and 15 m/s²")
        }
        guard t.hardBraking < t.extremeBraking, t.hardAcceleration < t.extremeAcceleration else {
            throw ConfigurationError.invalid("each 'hard' threshold must be below its 'extreme' threshold")
        }
        guard slots.count == 5, slots[0].pid == 0x0d else {
            throw ConfigurationError.invalid("slot 1 must be vehicle speed")
        }
        for s in slots.dropFirst() where !Configuration.selectablePIDs.contains(s.pid) {
            throw ConfigurationError.invalid(String(format: "PID %02X can't be selected", s.pid))
        }
        guard Set(slots.map(\.pid)).count == 5 else { throw ConfigurationError.invalid("each parameter can be selected once") }
    }

    /// Checks a proposed change against what's on the device: new interval bytes must be
    /// known-writable values, and slot 1's interval can't change (its meaning isn't decoded).
    public func validateChange(from current: Configuration) throws {
        try validate()
        guard slots[0].intervalByte == current.slots[0].intervalByte else {
            throw ConfigurationError.invalid("slot 1 (speed) interval can't be changed yet")
        }
        for (new, old) in zip(slots.dropFirst(), current.slots.dropFirst()) where new.intervalByte != old.intervalByte {
            guard Configuration.writableIntervalBytes.contains(new.intervalByte) else {
                throw ConfigurationError.invalid("interval byte \(new.intervalByte) isn't one of the supported values")
            }
        }
    }
}

extension CarChipSession {
    /// Writes a new recording configuration the way the Davis SDK does, then reads it back.
    /// Call only after the user confirms the change. Logged data is not erased.
    /// Returns the configuration as read back from the device.
    @discardableResult
    public func unsafeWriteConfiguration(_ new: Configuration) async throws -> Configuration {
        let current = try await configuration()
        try new.validateChange(from: current)
        let main = try new.eepromBytes()
        // The backup copy (EEPROM 16–1d) holds only speed bands and thresholds. Leave it alone
        // when those don't change, so a slot change is a single write and the stored copy keeps
        // its exact original values.
        let thresholdsChanged = new.thresholds != current.thresholds
        let backup = try new.backupBytes()

        try await unsafeWrite(WriteCommand(code: 0x09, payload: main, name: "configuration",
                                           effect: "Changes the recording configuration."))
        if thresholdsChanged {
            try await unsafeWrite(WriteCommand(code: 0x0d, payload: [0x01, 0x03, 0x00, 0x00, 0x16, 0x00, 0x08] + backup,
                                               name: "configuration backup", effect: "Updates the configuration's backup copy."))
        }

        let readBack = try await configuration()
        guard try readBack.eepromBytes() == main else {
            throw ConfigurationError.readBackMismatch("configuration \(try readBack.eepromBytes()) ≠ \(main)")
        }
        if thresholdsChanged {
            let storedBackup = try await send(.memoryRead(space: 0x03, address: 0x16, length: 8)).payload
            guard storedBackup == backup else {
                throw ConfigurationError.readBackMismatch("backup copy \(storedBackup) ≠ \(backup)")
            }
        }
        return readBack
    }
}
