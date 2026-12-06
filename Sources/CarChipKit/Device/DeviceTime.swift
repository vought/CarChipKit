import Foundation

/// A wall-clock reading from the CarChip's own clock, exactly as logged.
///
/// The CarChip clock has no time zone and no backup battery, so it can be far from
/// real time (Docs/PROTOCOL.md §5). Keep these as-is and convert with `ClockCorrection`.
public struct DeviceTimestamp: Hashable, Comparable, Sendable, Codable, CustomStringConvertible {
    public var year: Int
    public var month: Int
    public var day: Int
    public var hour: Int
    public var minute: Int
    public var second: Int

    public init(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int) {
        self.year = year; self.month = month; self.day = day
        self.hour = hour; self.minute = minute; self.second = second
    }

    /// Decodes the 7-byte BCD clock: seconds, minutes, hours, day, month, weekday (ignored), year − 2000.
    /// Returns nil if the bytes aren't a valid date (corrupt records exist; the SDK checks this too).
    public init?<C: Collection>(bcd bytes: C) where C.Element == UInt8 {
        let b = Array(bytes)
        guard b.count >= 7 else { return nil }
        func bcd(_ v: UInt8) -> Int? {
            let hi = Int(v >> 4), lo = Int(v & 0x0f)
            return hi < 10 && lo < 10 ? hi * 10 + lo : nil
        }
        guard let s = bcd(b[0] & 0x7f), let mi = bcd(b[1] & 0x7f), let h = bcd(b[2] & 0x3f),
              let d = bcd(b[3] & 0x3f), let mo = bcd(b[4] & 0x1f), let y = bcd(b[6]),
              (1...12).contains(mo), (1...31).contains(d), h < 24, mi < 60, s < 60 else { return nil }
        self.init(year: 2000 + y, month: mo, day: d, hour: h, minute: mi, second: s)
    }

    /// The reading as a `Date`, treating device time as if it were UTC.
    /// Only meaningful for arithmetic between device times; use `ClockCorrection` for real time.
    public var floatingDate: Date {
        DeviceTimestamp.utcCalendar.date(from: DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
    }

    public init(floatingDate date: Date) {
        let c = DeviceTimestamp.utcCalendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        self.init(year: c.year!, month: c.month!, day: c.day!, hour: c.hour!, minute: c.minute!, second: c.second!)
    }

    /// The wall-clock reading of `date` in `timeZone` (default: this Mac's zone).
    public init(date: Date, timeZone: TimeZone = .current) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        self.init(year: c.year!, month: c.month!, day: c.day!, hour: c.hour!, minute: c.minute!, second: c.second!)
    }

    /// 8-byte payload for the set-clock command (see `WriteCommand.setClock`).
    var setClockPayload: [UInt8] {
        func bcd(_ v: Int) -> UInt8 { UInt8((v / 10) << 4 | (v % 10)) }
        return [bcd(second), bcd(minute), bcd(hour), bcd(day), bcd(month), 0x00, bcd(year - 2000), 0x00]
    }

    public func adding(seconds: Int) -> DeviceTimestamp {
        DeviceTimestamp(floatingDate: floatingDate.addingTimeInterval(TimeInterval(seconds)))
    }

    public static func < (a: DeviceTimestamp, b: DeviceTimestamp) -> Bool { a.floatingDate < b.floatingDate }

    public var description: String {
        String(format: "%04d-%02d-%02d %02d:%02d:%02d", year, month, day, hour, minute, second)
    }

    static let utcCalendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
}

/// Maps device time to real time, from one simultaneous reading of both
/// (taken at download).
public struct ClockCorrection: Hashable, Sendable, Codable {
    public var deviceTime: DeviceTimestamp
    public var realTime: Date

    public init(deviceTime: DeviceTimestamp, realTime: Date) {
        self.deviceTime = deviceTime
        self.realTime = realTime
    }

    /// Seconds to add to a device time to get real time (includes the time-zone difference).
    public var offset: TimeInterval { realTime.timeIntervalSince(deviceTime.floatingDate) }

    /// How far the device clock is behind (positive) or ahead of the local wall clock
    /// in `timeZone`, ignoring the time-zone difference. This is what to show users.
    public func drift(in timeZone: TimeZone = .current) -> TimeInterval {
        DeviceTimestamp(date: realTime, timeZone: timeZone).floatingDate.timeIntervalSince(deviceTime.floatingDate)
    }

    /// Real time for a logged device time. Only valid for records logged since the
    /// device clock last jumped; use `realDates(for:)` to apply that rule to a whole log.
    public func realDate(for timestamp: DeviceTimestamp) -> Date {
        timestamp.floatingDate.addingTimeInterval(offset)
    }

    /// Real times for the records this correction is valid for, keyed by record offset.
    ///
    /// The device clock jumps at every power-up (it resumes from its last saved value)
    /// and when the clock is set, so a correction taken at download only applies to
    /// records after the last power-up or clock-set record. Earlier records get no
    /// real time until a better method exists (e.g. chaining corrections across downloads).
    public func realDates(for records: [LogRecord]) -> [Int: Date] {
        let lastJump = records.lastIndex {
            if case .event(let code, _, _) = $0.kind { code == .powerUp || code == .clockSet } else { false }
        }
        guard let lastJump else { return [:] }
        var out: [Int: Date] = [:]
        for r in records[lastJump...] {
            if case .event(_, _, let t?) = r.kind { out[r.offset] = realDate(for: t) }
        }
        return out
    }
}
