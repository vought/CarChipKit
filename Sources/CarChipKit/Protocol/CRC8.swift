/// CRC-8/SAE-J1850, the checksum on every CarChip frame.
///
/// Polynomial 0x1D, initial value 0xFF, MSB-first, final XOR 0xFF.
/// See Docs/PROTOCOL.md §3.
public enum CRC8 {
    public static func j1850<C: Collection>(_ bytes: C) -> UInt8 where C.Element == UInt8 {
        var crc: UInt8 = 0xFF
        for byte in bytes {
            crc ^= byte
            for _ in 0..<8 {
                crc = (crc & 0x80) != 0 ? (crc << 1) ^ 0x1D : crc << 1
            }
        }
        return crc ^ 0xFF
    }
}
