/// Splits a downloaded log buffer into records. Pure function of the bytes.
///
/// Format (Docs/PROTOCOL.md §6): `header data[header & 0x0F]`, where the high nibble is
/// the record kind. Never throws: anything not understood becomes `.unknown`.
public enum LogParser {
    /// Headers the Davis SDK's validator accepts. Others are treated as corrupt bytes.
    static func isValidHeader(_ h: UInt8) -> Bool {
        h == 0x13 || h == 0x1a || (0x30...0x3f).contains(h) || h == 0xb2 || h == 0xb3 || h == 0xc1
    }

    public static func parse(_ buffer: [UInt8]) -> [LogRecord] {
        var records: [LogRecord] = []
        var i = 0
        while i < buffer.count {
            let header = buffer[i]
            guard isValidHeader(header) else {
                // Same recovery as the SDK: skip one byte and keep going.
                records.append(LogRecord(offset: i, header: header, data: [], kind: .unknown(reason: .invalidHeader)))
                i += 1
                continue
            }
            let length = Int(header & 0x0f)
            let end = i + 1 + length
            guard end <= buffer.count else {
                records.append(LogRecord(offset: i, header: header, data: Array(buffer[(i + 1)...]),
                                         kind: .unknown(reason: .truncated)))
                break
            }
            let data = Array(buffer[(i + 1)..<end])
            records.append(LogRecord(offset: i, header: header, data: data, kind: decode(header: header, data: data)))
            i = end
        }
        return records
    }

    static func decode(header: UInt8, data: [UInt8]) -> LogRecord.Kind {
        switch header & 0xf0 {
        case 0x10:
            guard data.count >= 3 else { return .unknown(reason: .malformed) }
            let value = UInt16(data[1]) | UInt16(data[2]) << 8
            let time = data.count >= 10 ? DeviceTimestamp(bcd: data[3..<10]) : nil
            return .event(code: EventCode(rawValue: data[0]), value: value, time: time)
        case 0x30:
            guard let code = data.first else { return .unknown(reason: .malformed) }
            return .status(code: StatusCode(rawValue: code), data: Array(data.dropFirst()))
        case 0xb0:
            guard let pid = data.first, data.count >= 2 else { return .unknown(reason: .malformed) }
            return .obdSample(pid: pid, data: Array(data.dropFirst()))
        case 0xc0:
            guard header == 0xc1, let v = data.first else { return .unknown(reason: .notYetDecoded) }
            return .speedSample(kmh: Int(v))
        default:
            return .unknown(reason: .notYetDecoded)
        }
    }
}
