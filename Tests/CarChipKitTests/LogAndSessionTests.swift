import Foundation
import Testing
@testable import CarChipKit

@Suite struct LogParserTests {
    @Test func capturedLogParsesCompletely() {
        let buffer = Fixtures.logBuffer
        #expect(buffer.count == 322)
        let records = LogParser.parse(buffer)
        #expect(records.count == 48)
        #expect(records.allSatisfy { if case .unknown = $0.kind { false } else { true } })
        // Every byte accounted for, in order.
        #expect(records.flatMap(\.bytes) == buffer)
    }

    @Test func capturedLogContents() {
        let records = LogParser.parse(Fixtures.logBuffer)
        func events(_ code: EventCode) -> [LogRecord] {
            records.filter { if case .event(let c, _, _) = $0.kind { c == code } else { false } }
        }
        let powerUps = events(.powerUp)
        #expect(powerUps.count == 2)
        if case .event(_, _, let t) = powerUps[1].kind {
            #expect(t == DeviceTimestamp(year: 2023, month: 1, day: 22, hour: 14, minute: 54, second: 45))
        }
        #expect(events(.clockRollover).count == 14)
        #expect(events(.linkUSB).count == 2)
        #expect(events(.tripStart).isEmpty)

        if case .event(.timestamp, let value, nil) = records[46].kind { #expect(value == 1856) }
        else { Issue.record("record 46 should be a timestamp") }

        if case .status(.download, _) = records.last!.kind {} else { Issue.record("last record should be Download") }
    }

    @Test func unknownAndBrokenRecordsAreKept() {
        // invalid header, a power-up event (3 data bytes), a b3 sample with too little data, a truncated 1a record
        let buffer: [UInt8] = [0x00, 0x13, 0x10, 0x00, 0x00, 0xb2, 0x0c, 0x1a, 0x1a, 0x60]
        let r = LogParser.parse(buffer)
        #expect(r.count == 4)
        #expect(r[0].kind == .unknown(reason: .invalidHeader))
        #expect(r[1].kind == .event(code: .powerUp, value: 0, time: nil))
        #expect(r[2].kind == .obdSample(pid: 0x0c, data: [0x1a]))
        #expect(r[3].kind == .unknown(reason: .truncated))
        #expect(r[3].offset == 8)
    }
}

@Suite struct TimeTests {
    @Test func clockCorrectionMapsDeviceTimeToRealTime() {
        let device = DeviceTimestamp(year: 2023, month: 1, day: 22, hour: 15, minute: 17, second: 48)
        let real = Date(timeIntervalSince1970: 1_795_000_000)
        let c = ClockCorrection(deviceTime: device, realTime: real)
        #expect(c.realDate(for: device) == real)
        #expect(c.realDate(for: device.adding(seconds: -3600)) == real.addingTimeInterval(-3600))
    }

    @Test func correctionOnlyAppliesSinceLastPowerUp() {
        let records = LogParser.parse(Fixtures.logBuffer)
        let device = DeviceTimestamp(year: 2023, month: 1, day: 22, hour: 15, minute: 17, second: 48)
        let dates = ClockCorrection(deviceTime: device, realTime: Date()).realDates(for: records)
        // Only the second power-up (offset 0x11c) is after the last clock jump; the
        // January rollovers belong to an earlier power cycle and get no real time.
        #expect(Array(dates.keys) == [0x11c])
    }
}

@Suite struct SessionTests {
    @Test func readsTypedRepliesOverReplayLink() async throws {
        let session = CarChipSession(link: Fixtures.replayLink())
        try await session.open()
        let clock = try await session.clockReading()
        #expect(clock.serialNumber.description == "N-0120-C")
        let info = try await session.identity()
        #expect(info.productNumber == "8226")
        let memory = try await session.memoryInformation()
        #expect(memory.usedPages == 2)
    }

    @Test func downloadEverythingProducesARawArchive() async throws {
        let session = CarChipSession(link: Fixtures.replayLink())
        try await session.open()
        let dl = try await session.downloadEverything(usbID: USBDeviceID(vendorID: 0x1b87, productID: 1))
        #expect(dl.streams.count == 3)
        #expect(dl.logBuffer == Fixtures.logBuffer)
        #expect(dl.logRecords.count == 48)
        #expect(dl.streams[0].frames.count == 15)
        #expect(dl.streams.first { $0.payload.bytes == [0] }?.note != nil)    // area 00 answered with code 10
        #expect(dl.streams.first { $0.payload.bytes == [2] }?.buffer.bytes.isEmpty == true)
        #expect(dl.identity?.modelName == "CarChip Pro")
        #expect(dl.clockCorrection != nil)
    }

    @Test func archiveRoundTripsThroughJSON() async throws {
        let session = CarChipSession(link: Fixtures.replayLink())
        try await session.open()
        let dl = try await session.downloadEverything(usbID: nil)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".carchip.json")
        defer { try? FileManager.default.removeItem(at: url) }
        try dl.write(to: url)
        let back = try RawDownload.read(from: url)
        #expect(back.logBuffer == dl.logBuffer)
        #expect(back.logRecords == dl.logRecords)
        #expect(back.clock == dl.clock)
        #expect(back.formatVersion == RawDownload.currentFormatVersion)
    }

    @Test func silentDeviceTimesOutAfterRetries() async throws {
        let link = ReplayLink(script: [:])
        let session = CarChipSession(link: link)
        await session.setTimeoutForTesting(.milliseconds(50))
        try await session.open()
        await #expect(throws: CarChipError.timeout(command: "serial number and time")) {
            _ = try await session.clockReading()
        }
        #expect(link.written.count == 3)
    }

    @Test func refusesToSendWhenClosed() async {
        let session = CarChipSession(link: Fixtures.replayLink())
        await #expect(throws: CarChipError.notOpen) { _ = try await session.clockReading() }
    }
}

extension CarChipSession {
    func setTimeoutForTesting(_ d: Duration) { replyTimeout = d }
}

@Suite struct WriteTests {
    let time = DeviceTimestamp(year: 2026, month: 11, day: 26, hour: 11, minute: 45, second: 7)

    @Test func setClockPayloadMatchesSDKLayout() {
        let cmd = WriteCommand.setClock(to: time)
        #expect(cmd.code == 0x0a)
        #expect(cmd.payload == hex("07 45 11 26 11 00 26 00"))
        let encoded = cmd.request.encoded
        #expect(Array(encoded.prefix(3)) == hex("55 0a 08"))
        #expect(encoded.last == CRC8.j1850(encoded.dropLast()))
    }

    @Test func setClockPayloadRoundTripsThroughClockDecoder() {
        #expect(DeviceTimestamp(bcd: WriteCommand.setClock(to: time).payload.prefix(7)) == time)
    }

    @Test func unsafeWriteAcceptsEmptyAcknowledgement() async throws {
        let request = WriteCommand.setClock(to: time).request.encoded
        let link = ReplayLink(script: [request: [Fixtures.report("55 0e 00 ef")]])
        let session = CarChipSession(link: link)
        try await session.open()
        try await session.unsafeWrite(.setClock(to: time))
        #expect(link.written == [request])
    }

    @Test func unsafeWriteIsNotRetried() async throws {
        let link = ReplayLink(script: [:])
        let session = CarChipSession(link: link)
        await session.setTimeoutForTesting(.milliseconds(50))
        try await session.open()
        await #expect(throws: CarChipError.self) { try await session.unsafeWrite(.setClock(to: time)) }
        #expect(link.written.count == 1)
    }

    @Test func localTimeConversion() {
        let utc = TimeZone(identifier: "UTC")!
        let d = DeviceTimestamp(date: Date(timeIntervalSince1970: 0), timeZone: utc)
        #expect(d == DeviceTimestamp(year: 1970, month: 1, day: 1, hour: 0, minute: 0, second: 0))
    }
}

@Suite struct TripTests {
    let records = LogParser.parse(Fixtures.firstDrive)

    @Test func firstDriveParsesWithNothingUnknown() {
        #expect(records.flatMap(\.bytes) == Fixtures.firstDrive)
        #expect(records.allSatisfy { if case .unknown = $0.kind { false } else { true } })
    }

    @Test func firstDriveTrip() throws {
        let trips = TripExtractor.trips(from: records)
        #expect(trips.count == 1)
        let t = try #require(trips.first)
        #expect(t.powerUp == DeviceTimestamp(year: 2025, month: 6, day: 1, hour: 9, minute: 0, second: 0))
        #expect(t.durationSeconds == 373)
        #expect(t.speedsKmh.count == 217)
        #expect(t.speedsKmh.max() == 49)
        #expect(t.maxSpeedKmh == 50)
        // 1 Hz is the only rate that fits: 217 samples inside a 373 s power cycle.
        #expect(t.speedsKmh.count <= t.durationSeconds!)
        // 217 one-second samples plus the solved gap per OBD query, interpolated.
        #expect(abs(t.obdGapSeconds - (373.0 - 217.0) / 102.0) < 1e-9)
        #expect(t.distanceKm > 3.4 && t.distanceKm < 3.7)
        #expect(t.events.count == 1)
        #expect(t.events.first?.code == StatusCode(rawValue: 0x95))
        #expect(t.events.first?.speedKmh == 23)
    }

    @Test func obdReadingsDecodeWithStandardFormulas() throws {
        let t = try #require(TripExtractor.trips(from: records).first)
        let rpm = t.readings(.engineRPM).map(\.value)
        #expect(rpm.first == 890)              // b3 0c e8 0d → 0x0de8 / 4
        #expect(rpm.max() == 2270)
        let coolant = t.readings(.coolantTemperature).map(\.value)
        #expect(coolant.first == 10)           // 0x32 − 40
        #expect(coolant.last == 52)
        #expect(t.readings(.intakeAirTemperature).map(\.value).min() == 8)
    }

    @Test func obdReadingDescriptions() {
        #expect(OBDReading(pid: 0x0c, data: [0x97, 0x11]).description == "Engine RPM 1126 rpm")
        #expect(OBDReading(pid: 0x42, data: [0x01, 0x02]).value == nil)
    }
}

@Suite struct VINTests {
    @Test func vinModeCommand() {
        let on = WriteCommand.setVINMode(true)
        #expect(on.code == 0x22)
        #expect(on.payload == [1])
        #expect(WriteCommand.setVINMode(false).payload == [0])
        #expect(on.timeout == .seconds(5))
    }

    @Test func vinFromSDKDocumentationExample() throws {
        // Log records from the SDK's EnableVinMode documentation, inside a minimal trip.
        let buffer = hex("1a 10 00 00 00 00 12 26 11 00 26")
            + hex("3f 40 31 59 56 46 50 38 30 43 37 34 35 4e 32 30")
            + hex("34 41 34 38 36")
            + hex("c1 10 13 40 05 00")
        let trip = try #require(TripExtractor.trips(from: LogParser.parse(buffer)).first)
        #expect(trip.vin == "1YVFP80C745N20486")
    }

    @Test func settingsAreReadOnly() {
        for c: ReadCommand in [.ledEnabled, .beepEnabled, .vinModeEnabled, .carType, .troubleByte] {
            #expect(!WriteCommandCodes.all.contains(c.code))
        }
    }
}

@Suite struct ConfigurationTests {
    // Real 01 reply from the CarChip Pro, firmware 3.21 (Captures/2026-11-26_cmd01_configuration.txt).
    static let reply = hex("08 00 03 15 04 04 00 23 41 55 ef f5 00 09 12 0d 0c 11 05 0f 20 01 01 08 08")

    @Test func decodesThresholds() throws {
        let c = try Configuration(payload: Self.reply)
        #expect(c.thresholds.speedBandsMPH == [35, 65, 85])
        #expect(abs(c.thresholds.hardBraking - 12 / 3.6) < 1e-9)
        #expect(abs(c.thresholds.extremeBraking - 18 / 3.6) < 1e-9)
        #expect(abs(c.thresholds.hardAcceleration - 9 / 3.6) < 1e-9)
        #expect(abs(c.thresholds.extremeAcceleration - 18 / 3.6) < 1e-9)
        #expect(c.firmwareBytes == [0x03, 0x15, 0x04])
        #expect(c.systemStatus == 0)
    }

    @Test func decodesSlotsMatchingTheDrive() throws {
        let c = try Configuration(payload: Self.reply)
        #expect(c.slots.map(\.pid) == [0x0d, 0x0c, 0x11, 0x05, 0x0f])
        #expect(c.slots.map(\.intervalSeconds) == [1, 5, 5, 40, 40])
    }

    @Test func tripSetupRecordsCarryTheSameConfiguration() throws {
        let trip = try #require(TripExtractor.trips(from: LogParser.parse(Fixtures.firstDrive)).first)
        let fromTrip = try #require(trip.configuration)
        let fromDevice = try Configuration(payload: Self.reply)
        #expect(fromTrip.thresholds == fromDevice.thresholds)
        #expect(fromTrip.slots == fromDevice.slots)
    }

    @Test func configurationReadIsNotAWriteCode() {
        #expect(!WriteCommandCodes.all.contains(ReadCommand.configuration.code))
    }
}

@Suite struct ConfigurationWriteTests {
    let current = try! Configuration(payload: ConfigurationTests.reply)

    @Test func encoderReproducesTheDevicesOwnBytes() throws {
        // EEPROM 03–14 as read from the unit (= bytes 7–24 of the 01 reply).
        #expect(try current.eepromBytes() == Array(ConfigurationTests.reply[7...]))
    }

    @Test func backupCopyFollowsSDKFormula() throws {
        // The unit's stored copy is 38 69 89 32 23 19 32 cd: same speeds, thresholds off by one
        // (written from slightly different values). The SDK's formula gives:
        #expect(try current.backupBytes() == [56, 105, 137, 51, 34, 26, 51, ~UInt8(51)])
    }

    @Test func validationRejectsBadValues() {
        var c = current
        c.thresholds.speedBandsMPH = [65, 35, 85]
        #expect(throws: ConfigurationError.self) { try c.validate() }
        c = current
        c.thresholds.hardBraking = 6
        #expect(throws: ConfigurationError.self) { try c.validate() }
        c = current
        c.slots[0].pid = 0x0c
        #expect(throws: ConfigurationError.self) { try c.validate() }
        c = current
        c.slots[2].pid = 0x0c   // duplicate RPM
        #expect(throws: ConfigurationError.self) { try c.validate() }
        c = current
        c.slots[3].intervalByte = 7
        #expect(throws: ConfigurationError.self) { try c.validateChange(from: current) }
    }

    @Test func writeSequenceMatchesSDKAndIsVerified() async throws {
        var new = current
        new.thresholds.speedBandsMPH = [45, 60, 75]
        new.slots[4] = .init(pid: 0x04, intervalByte: 2)   // engine load every 10 s instead of intake air
        let main = try new.eepromBytes()
        let backup = try new.backupBytes()
        let ack = Fixtures.report("55 0e 00 ef")
        func reply(_ payload: [UInt8]) -> [UInt8] {
            var f: [UInt8] = [0x55, 0x0e, UInt8(payload.count)] + payload
            f.append(CRC8.j1850(f))
            return Fixtures.report(f.map { String(format: "%02x", $0) }.joined(separator: " "))
        }
        let write09 = Frame(code: 0x09, payload: main).encoded
        let write0d = Frame(code: 0x0d, payload: [0x01, 0x03, 0x00, 0x00, 0x16, 0x00, 0x08] + backup).encoded
        let readBackup = ReadCommand.memoryRead(space: 0x03, address: 0x16, length: 8).request.encoded
        // The fake returns the old config first, then the new one, as a real device would.
        let link = SequencedLink(script: [
            Fixtures.requestConfiguration: [[Fixtures.replyConfiguration], [reply(Array(ConfigurationTests.reply[0..<7]) + main)]],
            write09: [[ack]], write0d: [[ack]], readBackup: [[reply(backup)]],
        ])
        let session = CarChipSession(link: link)
        try await session.open()
        let stored = try await session.unsafeWriteConfiguration(new)
        #expect(stored.thresholds.speedBandsMPH == [45, 60, 75])
        #expect(link.written == [Fixtures.requestConfiguration, write09, write0d, Fixtures.requestConfiguration, readBackup])
    }

    @Test func slotOnlyChangeIsASingleWrite() async throws {
        var new = current
        new.slots[3].intervalByte = 2
        let main = try new.eepromBytes()
        let ack = Fixtures.report("55 0e 00 ef")
        var f: [UInt8] = [0x55, 0x0e, 25] + Array(ConfigurationTests.reply[0..<7]) + main
        f.append(CRC8.j1850(f))
        let readBack = Fixtures.report(f.map { String(format: "%02x", $0) }.joined(separator: " "))
        let write09 = Frame(code: 0x09, payload: main).encoded
        let link = SequencedLink(script: [Fixtures.requestConfiguration: [[Fixtures.replyConfiguration], [readBack]], write09: [[ack]]])
        let session = CarChipSession(link: link)
        try await session.open()
        let stored = try await session.unsafeWriteConfiguration(new)
        #expect(stored.slots[3].intervalByte == 2)
        #expect(link.written == [Fixtures.requestConfiguration, write09, Fixtures.requestConfiguration])
    }

    @Test func readPathRefusesTheMemoryWriteForm() {
        #expect(ReadCommand.memoryRead(space: 3, address: 0x16, length: 8).isMemoryRead)
        #expect(ReadCommand.memoryRead(space: 3, address: 0x16, length: 8).request.encoded[3] == 0x00)
    }
}

/// Like ReplayLink, but each repeat of the same request gets the next scripted answer.
final class SequencedLink: CarChipLink, @unchecked Sendable {
    private let lock = NSLock()
    private var script: [[UInt8]: [[[UInt8]]]]
    private let queue = ReceiveQueue()
    private(set) var written: [[UInt8]] = []
    init(script: [[UInt8]: [[[UInt8]]]]) { self.script = script }
    func open() async throws {}
    func close() async {}
    func write(_ bytes: [UInt8]) async throws {
        let replies: [[UInt8]] = lock.withLock {
            written.append(bytes)
            guard var answers = script[bytes], !answers.isEmpty else { return [] }
            let first = answers.removeFirst()
            script[bytes] = answers.isEmpty ? [first] : answers
            return first
        }
        for r in replies { queue.push(r) }
    }
    func receive(timeout: Duration) async throws -> [UInt8] {
        guard let c = await queue.next(timeout: timeout) else { throw CarChipError.timeout(command: "receive") }
        return c
    }
    func discardPending() { queue.removeAll() }
}

@Suite struct TripSplittingTests {
    // Built from the structure of the 2026-11-26 evening log (LX570, VIN mode on):
    // power up → trip start → samples → trip end → wake up → samples → trip end → trip start (no power-up) → samples → trip end.
    static func ts(_ h: Int, _ m: Int, _ s: Int) -> [UInt8] {
        func b(_ v: Int) -> UInt8 { UInt8((v / 10) << 4 | (v % 10)) }
        return [b(s), b(m), b(h), b(26), b(11), 0x01, b(26)]
    }
    static var log: [UInt8] {
        var l: [UInt8] = []
        l += [0x1a, 0x10, 0, 0] + ts(13, 39, 21)                       // power up
        l += [0x3f, 0x40] + Array("JTJHY00W100000".utf8) + [0x34, 0x41] + Array("001".utf8)
        l += [0x1a, 0x30, 0x06, 0x00] + ts(13, 39, 21)                  // trip start, protocol 6
        for v in [0, 10, 20, 30] { l += [0xc1, UInt8(v)] }
        l += [0xb3, 0x0c, 0x40, 0x1f]                                   // RPM 2000
        for v in [40, 40] { l += [0xc1, UInt8(v)] }
        l += [0x13, 0x40, 16, 0x00]                                     // trip end: 16 s
        l += [0x1a, 0x13, 0x10, 0x0e] + ts(13, 39, 21)                  // wake up 3600 s after 13:39:21
        for v in [5, 5, 5] { l += [0xc1, UInt8(v)] }
        l += [0x13, 0x40, 3, 0x00]
        l += [0x1a, 0x30, 0x06, 0x00] + ts(20, 32, 32)                  // trip start without power-up
        for v in [80, 81, 82] { l += [0xc1, UInt8(v)] }
        l += [0x13, 0x40, 3, 0x00]
        return l
    }

    @Test func splitsAtWakeUpAndTripStart() throws {
        let trips = TripExtractor.trips(from: LogParser.parse(Self.log))
        #expect(trips.count == 3)
        #expect(trips[0].start == DeviceTimestamp(year: 2026, month: 11, day: 26, hour: 13, minute: 39, second: 21))
        #expect(trips[1].start == DeviceTimestamp(year: 2026, month: 11, day: 26, hour: 14, minute: 39, second: 21))
        #expect(trips[2].start == DeviceTimestamp(year: 2026, month: 11, day: 26, hour: 20, minute: 32, second: 32))
        #expect(trips[0].vin == "JTJHY00W100000001")
        #expect(trips[0].busProtocol == 6)
        #expect(trips.map(\.speeds.count) == [6, 3, 3])
    }

    @Test func obdGapsStretchTheTimelineToTheLoggedDuration() throws {
        let t = try #require(TripExtractor.trips(from: LogParser.parse(Self.log)).first)
        // 6 speed samples + 1 OBD record over 16 s → the OBD query took 10 s.
        #expect(t.obdGapSeconds == 10)
        #expect(t.speeds.map(\.time) == [0, 1, 2, 3, 14, 15])
        #expect(t.readings(.engineRPM).first?.time == 4)
        // Distance: trapezoids 0–30 km/h over 3 s, 30→40 across the 11 s gap, then 40 km/h.
        let first3: Double = 5 + 15 + 25          // 0→10, 10→20, 20→30 km/h, 1 s each
        let gap: Double = 11 * 35                  // 30→40 km/h across 11 s
        let tail: Double = 40 + 40                 // 40→40 for 1 s, last sample 1 s
        let expectedKm = (first3 + gap + tail) / 3600
        #expect(abs(t.distanceKm - expectedKm) < 1e-9)
    }

    @Test func timeInSpeedBandsCoversTheWholeTrip() throws {
        let t = try #require(TripExtractor.trips(from: LogParser.parse(Self.log)).last)
        let bands = t.timeInSpeedBands([25, 65, 85])
        #expect(bands.count == 4)
        #expect(bands.map(\.seconds).reduce(0, +) == 3)        // 2 one-second intervals + the last sample
        #expect(bands[1].seconds == 3)                           // 80–82 km/h ≈ 50–51 mph
    }
}

@Suite struct TripCatalogTests {
    func download(_ log: [UInt8], at seconds: Double) -> RawDownload {
        var dl = RawDownload(usbID: nil, startedAt: Date(timeIntervalSince1970: seconds))
        dl.streams = [.init(command: 0x03, payload: HexBytes([]), frames: [], buffer: HexBytes(log), note: nil)]
        return dl
    }

    @Test func sameTripInSeveralDownloadsAppearsOnce() {
        let log = TripSplittingTests.log
        let merged = TripCatalog.merge([(nil, download(log, at: 100)), (nil, download(log, at: 200))])
        #expect(merged.count == 3)
        #expect(merged.allSatisfy { $0.downloadedAt == Date(timeIntervalSince1970: 200) })   // newest copy kept
    }

    @Test func tripsSurviveTheDeviceBeingCleared() {
        // Download 1 has the evening log; the device is then cleared, and download 2 holds only the first drive.
        let older = download(TripSplittingTests.log, at: 100)
        let newer = download(Fixtures.firstDrive, at: 200)
        let merged = TripCatalog.merge([(nil, newer), (nil, older)])
        #expect(merged.count == 4)
        // Newest trip first.
        #expect(merged.first?.trip.start == DeviceTimestamp(year: 2026, month: 11, day: 26, hour: 20, minute: 32, second: 32))
    }

    @Test func memoryWarningThreshold() throws {
        #expect(try MemoryInfo(payload: [0x08, 0x01, 0xf0, 0x07, 0x02, 0x00]).isNearlyFull == false)
        #expect(try MemoryInfo(payload: [0x08, 0x01, 0xf0, 0x07, 0xf4, 0x05]).isNearlyFull == true)   // 1524/2032 = 75%
    }
}
