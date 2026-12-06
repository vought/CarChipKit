// Fixture: a synthetic drive with the same record structure as a real CarChip Pro log
// (power up → setup records → 1 Hz speed samples interleaved with OBD samples → event →
// max speed → trip end → power down). The values are made up: a 373 s power cycle with
// 217 speed samples (0 → 49 km/h → 0) and 102 OBD samples.
extension Fixtures {
    static let firstDrive: [UInt8] = {
        var l: [UInt8] = []
        // Power up at 2025-06-01 09:00:00 (BCD: s m h day month weekday year).
        l += [0x1a, 0x10, 0x00, 0x00, 0x00, 0x00, 0x09, 0x01, 0x06, 0x00, 0x25]
        // Previous power cycle length, supported-PID bitmaps, speed bands + thresholds,
        // selected parameters (PIDs 0D 0C 11 05 0F + interval bytes), version, readiness.
        l += hex("""
            13 12 dd 00 35 e2 83 c8 9f 7f 35 e4 00 20 dc fa 35 e3 1f b1 05 91 35 e1 93 e8 9f bf
            39 30 23 41 55 ef f5 00 09 12 3b 31 0d 0c 11 05 0f 20 01 01 08 08
            34 80 03 15 04 34 42 07 6d 00
            """.replacingOccurrences(of: "\n", with: " ").split(separator: " ").joined(separator: " "))

        // Speed profile: up to 49 km/h, cruise, back to 0.
        let speeds: [Int] = (0..<217).map { i in
            switch i {
            case ..<60: return i * 49 / 59
            case 60..<160: return 45 + (i % 5)
            default: return max(0, (216 - i) * 45 / 56)
            }
        }
        var coolant = 50   // raw: 10 °C
        var round = 0
        for (i, v) in speeds.enumerated() {
            l += [0xc1, UInt8(v)]
            if i == 120 { l += [0x31, 0x95, 0x32, 0x35, 0x17] }   // event marker, event speed 23 km/h
            guard i % 5 == 4 else { continue }
            // One OBD round per 5 speed samples: RPM (2 bytes, little-endian) and throttle.
            let rpmRaw = (800 + v * 30) * 4
            l += [0xb3, 0x0c, UInt8(rpmRaw & 0xff), UInt8(rpmRaw >> 8)]
            l += [0xb2, 0x11, UInt8(40 + v / 2)]
            // Every sixth round: coolant and intake-air temperature.
            if round % 6 == 0 && round / 6 < 8 {
                l += [0xb2, 0x05, UInt8(coolant), 0xb2, 0x0f, UInt8(48 + round / 6 % 5)]
                coolant += 6
            }
            round += 1
        }
        // Max speed 50 km/h, trip end and error 6 at 373 s, power down after 372 s.
        l += [0x32, 0x34, 0x32, 0x13, 0x40, 0x75, 0x01, 0x13, 0xe6, 0x75, 0x01, 0x13, 0x12, 0x74, 0x01]
        return l
    }()
}
