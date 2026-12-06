import Foundation

/// One drive (one engine run), assembled from the log.
///
/// Layout seen on a CarChip Pro 8226, firmware 3.21 (Docs/PROTOCOL.md §6):
/// Power up or Wake up → setup records (bus, VIN, supported PIDs, configuration) → Trip start
/// (not always logged) → speed samples (`c1`) interleaved with OBD samples (`b2`/`b3`) and event
/// records → Max speed → Trip end (value = seconds since the trip began) → Power down.
///
/// **Timing.** Speed is sampled once per second, but sampling pauses while the CarChip queries
/// each OBD parameter. Each query took ~3.6 s on a 2008 LX570 (~1.5 s on the first drive), so a
/// trip's real duration is samples × 1 s + OBD records × gap. The gap is solved per trip from the
/// Trip end duration, every sample gets an estimated time, and distance is integrated with linear
/// interpolation across the gaps.
public struct Trip: Sendable {
    public struct SpeedSample: Hashable, Sendable {
        /// Estimated seconds since the trip began.
        public var time: Double
        public var kmh: Int
    }

    /// Record offset where this trip's records begin.
    public var startOffset: Int
    /// Power-up (or wake-up) time on the device clock, when logged.
    public var powerUp: DeviceTimestamp?
    /// When the trip began: the Trip start record, else wake-up, else power-up.
    public var start: DeviceTimestamp?
    /// Seconds from `start` to the Trip end record.
    public var durationSeconds: Int?
    /// Vehicle bus protocol number from the trip's bus records (6 = CAN 11-bit 500 kbit/s).
    public var busProtocol: Int?
    /// Speed samples with estimated times.
    public private(set) var speeds: [SpeedSample] = []
    /// OBD readings with estimated times.
    public private(set) var obdReadings: [(time: Double, reading: OBDReading)] = []
    /// Driving events (hard braking etc.) with estimated times.
    public private(set) var events: [(time: Double, code: StatusCode, speedKmh: Int?)] = []
    /// Max speed record, km/h.
    public var maxSpeedKmh: Int?
    /// Estimated seconds the CarChip spent on each OBD query (0 when not derivable).
    public private(set) var obdGapSeconds: Double = 0
    var vinBytes: [UInt8] = []
    /// Setup records at trip start (supported PIDs, selected parameters, version, …), kept raw.
    public var setup: [LogRecord] = []

    // Raw order of samples while building; times are assigned in `finalize()`.
    fileprivate enum Item { case speed(Int), obd(OBDReading), event(StatusCode) }
    fileprivate var items: [Item] = []
    fileprivate var ended = false

    init(startOffset: Int) { self.startOffset = startOffset }

    public var speedsKmh: [Int] { speeds.map(\.kmh) }

    /// Vehicle identification number, if VIN mode was on (status records 40 + 41, ASCII).
    /// May be shorter than 17 characters when the device logged only the first record.
    public var vin: String? {
        vinBytes.isEmpty ? nil : String(decoding: vinBytes.filter { (0x20...0x7e).contains($0) }, as: UTF8.self)
    }

    /// True when the logged VIN is incomplete (fewer than 17 characters).
    public var vinIsPartial: Bool { (vin?.count ?? 17) < 17 }

    /// The configuration in effect for this trip, from its Speed bands (30) and Selected parameters (31) records.
    public var configuration: Configuration? {
        var t: Configuration.Thresholds?
        var s: [Configuration.Slot]?
        for r in setup {
            if case .status(let code, let data) = r.kind {
                if code.rawValue == 0x30 { t = Configuration.Thresholds(bytes: data) }
                if code.rawValue == 0x31 { s = Configuration.slots(bytes: data) }
            }
        }
        guard let t, let s else { return nil }
        return Configuration(thresholds: t, slots: s)
    }

    /// Device time when the trip ended.
    public var end: DeviceTimestamp? {
        guard let start, let durationSeconds else { return nil }
        return start.adding(seconds: durationSeconds)
    }

    /// Intervals between consecutive speed samples, with the average speed over each
    /// (linear interpolation across OBD gaps). The last sample counts for 1 s.
    private var intervals: [(seconds: Double, kmh: Double)] {
        guard !speeds.isEmpty else { return [] }
        var out: [(Double, Double)] = []
        for (a, b) in zip(speeds, speeds.dropFirst()) {
            out.append((b.time - a.time, Double(a.kmh + b.kmh) / 2))
        }
        out.append((1, Double(speeds.last!.kmh)))
        return out
    }

    /// Distance, km, from the speed samples with gaps interpolated.
    public var distanceKm: Double { intervals.reduce(0) { $0 + $1.seconds * $1.kmh / 3600 } }

    /// Seconds spent moving (estimated).
    public var movingSeconds: Int { Int(intervals.filter { $0.kmh > 0.5 }.reduce(0) { $0 + $1.seconds }.rounded()) }

    /// Seconds spent in each speed band: below the first threshold, between thresholds, above the last.
    /// Thresholds in mph (as the CarChip stores them); defaults to this trip's own configuration.
    public func timeInSpeedBands(_ thresholdsMPH: [Int]? = nil) -> [(lowerMPH: Int?, upperMPH: Int?, seconds: Double)] {
        let t = (thresholdsMPH ?? configuration?.thresholds.speedBandsMPH ?? [45, 60, 75]).sorted()
        var bands: [(Int?, Int?, Double)] = [(nil, t.first, 0)]
        for (lo, hi) in zip(t, t.dropFirst()) { bands.append((lo, hi, 0)) }
        bands.append((t.last, nil, 0))
        for iv in intervals {
            let mph = iv.kmh / 1.609344
            let i = t.firstIndex { mph < Double($0) } ?? t.count
            bands[i].2 += iv.seconds
        }
        return bands.map { ($0.0, $0.1, $0.2) }
    }

    /// All readings of one OBD quantity, in order.
    public func readings(_ q: OBDReading.Quantity) -> [(time: Double, value: Double)] {
        obdReadings.compactMap { r in
            r.reading.quantity == q ? r.reading.value.map { (r.time, $0) } : nil
        }
    }

    /// Assigns times: speed samples 1 s apart, plus `obdGapSeconds` after each OBD record.
    fileprivate mutating func finalize() {
        let nS = items.reduce(0) { if case .speed = $1 { $0 + 1 } else { $0 } }
        let nO = items.reduce(0) { if case .obd = $1 { $0 + 1 } else { $0 } }
        if let d = durationSeconds, nO > 0, Double(d) > Double(nS) {
            obdGapSeconds = (Double(d) - Double(nS)) / Double(nO)
        }
        var t = 0.0
        speeds = []; obdReadings = []; events = []
        for item in items {
            switch item {
            case .speed(let v): speeds.append(.init(time: t, kmh: v)); t += 1
            case .obd(let r): obdReadings.append((t, r)); t += obdGapSeconds
            case .event(let c): events.append((t, c, nil))
            }
        }
        // Event speeds follow their event records; reattach them.
        for (i, s) in eventSpeeds.enumerated() where i < events.count { events[i].speedKmh = s }
    }

    fileprivate var eventSpeeds: [Int?] = []
    fileprivate var hasData: Bool { !items.isEmpty || durationSeconds != nil }
}

public enum TripExtractor {
    /// Splits the log into trips at power-up, wake-up and trip-start records (a trip-start that
    /// follows its own power-up's setup stays in the same trip), and closes them at trip end.
    public static func trips(from records: [LogRecord]) -> [Trip] {
        var trips: [Trip] = []
        var current: Trip?

        func finish() {
            if var t = current, t.hasData {
                t.finalize()
                trips.append(t)
            }
            current = nil
        }

        func ensureCurrent(_ offset: Int) {
            if current == nil || current!.ended { finish(); current = Trip(startOffset: offset) }
        }

        for r in records {
            switch r.kind {
            case .event(.powerUp, _, let time):
                finish()
                current = Trip(startOffset: r.offset)
                current?.powerUp = time
                current?.start = time
            case .event(.wakeUp, let value, let time):
                finish()
                current = Trip(startOffset: r.offset)
                let woke = time?.adding(seconds: Int(value))   // value = seconds since the power-up the clock reading refers to
                current?.powerUp = woke
                current?.start = woke
            case .event(.tripStart, let value, let time):
                if current == nil || !current!.items.isEmpty || current!.ended {
                    finish()
                    current = Trip(startOffset: r.offset)
                }
                if let time { current?.start = time }
                current?.busProtocol = Int(value)
            case .event(let code, let value, _) where (0x19...0x23).contains(code.rawValue):
                ensureCurrent(r.offset)
                if current?.busProtocol == nil { current?.busProtocol = Int(value) }
                current?.setup.append(r)
            case .event(.tripEnd, let value, _):
                ensureCurrent(r.offset)
                current?.durationSeconds = Int(value)
                current?.ended = true
            case .speedSample(let kmh):
                ensureCurrent(r.offset)
                current?.items.append(.speed(kmh))
            case .obdSample(let pid, let data):
                ensureCurrent(r.offset)
                current?.items.append(.obd(OBDReading(pid: pid, data: data)))
            case .status(let code, let data):
                guard current != nil else { break }
                switch code.rawValue {
                case 0x34:
                    current?.maxSpeedKmh = data.first.map(Int.init)
                case 0x35:
                    // Event speed: belongs to the event just before it.
                    if current!.eventSpeeds.count > 0, current!.eventSpeeds.last! == nil {
                        current!.eventSpeeds[current!.eventSpeeds.count - 1] = data.first.map(Int.init)
                    }
                case 0x40, 0x41:
                    current?.vinBytes += data
                case 0x90...0x95:
                    current?.items.append(.event(code))
                    current?.eventSpeeds.append(nil)
                default:
                    if current!.items.isEmpty { current?.setup.append(r) }
                }
            default:
                break
            }
        }
        finish()
        return trips
    }
}
