// carchip: everyday command-line access to a CarChip.
//
//   carchip devices                 list attached CarChips (and ones held by e.g. UTM)
//   carchip info                    serial, model, clock, memory (read-only)
//   carchip download [--dir DIR]    read everything and save a raw archive (.carchip.json)
//   carchip settings                LED, alarm, VIN mode, car type (read-only)
//   carchip set-clock [--yes]       set the device clock to this Mac's local time (asks first)
//   carchip vin-mode on|off [--yes] record the vehicle's VIN before each trip (asks first)
//   carchip set-slot N PID SECONDS [--yes]  change recording slot N (2–5): OBD PID (hex) and interval (asks first)
//   carchip clear-logs [--dir DIR]  download + verify everything, then erase the CarChip's trip log (asks first; no --yes)
//   carchip decode FILE [--all]     print trips and records from an archive (.carchip.json) or raw buffer (.bin)
//
// Note: `download` makes the device append a "Download" record to its log, as the Davis software does.
import Foundation
import CarChipKit
import CarChipHID

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let showAllRecords = CommandLine.arguments.contains("--all")

func isSample(_ r: LogRecord) -> Bool {
    switch r.kind {
    case .speedSample, .obdSample: true
    default: false
    }
}

func printRecords(_ records: [LogRecord], correction: ClockCorrection?) {
    let formatter = DateFormatter()
    formatter.dateStyle = .medium
    formatter.timeStyle = .medium
    let realDates = correction?.realDates(for: records) ?? [:]
    var run: [LogRecord] = []
    func flushRun() {
        guard !run.isEmpty else { return }
        let speeds = run.filter { if case .speedSample = $0.kind { true } else { false } }.count
        print(String(format: "%04x  … %d samples (%d speed, %d OBD)  [--all to list]", run[0].offset, run.count, speeds, run.count - speeds))
        run.removeAll()
    }
    for r in records {
        if !showAllRecords && isSample(r) { run.append(r); continue }
        flushRun()
        var line = String(format: "%04x  ", r.offset) + r.description
        if let real = realDates[r.offset] {
            line += "  [real ≈ \(formatter.string(from: real))]"
        }
        print(line)
    }
    flushRun()
    let unknown = records.filter { if case .unknown = $0.kind { true } else { false } }.count
    print("\(records.count) records\(unknown > 0 ? ", \(unknown) not decoded" : "")")
}

func printTrips(_ records: [LogRecord]) {
    let trips = TripExtractor.trips(from: records)
    guard !trips.isEmpty else { return }
    func mph(_ kmh: Double) -> String { String(format: "%.0f km/h (%.0f mph)", kmh, kmh / 1.609344) }
    for (n, t) in trips.enumerated() {
        print("Trip \(n + 1)")
        if let start = t.start { print("  Started       \(start) (device clock)") }
        print("  Vehicle       \(t.vin.map { "VIN \($0)" + (t.vinIsPartial ? " (partial)" : "") } ?? "not identified (VIN mode off)")")
        if let d = t.durationSeconds, let end = t.end {
            print(String(format: "  Ended         %@ (%d:%02d later)", end.description, d / 60, d % 60))
        }
        print(String(format: "  Distance      %.2f km (%.2f mi), estimated from speed samples", t.distanceKm, t.distanceKm / 1.609344))
        print("  Driving       \(t.movingSeconds / 60) min moving; \(t.speeds.count) speed samples, \(t.obdReadings.count) OBD readings" +
              (t.obdGapSeconds > 1.5 ? String(format: " (speed paused ~%.1f s per OBD query)", t.obdGapSeconds) : ""))
        let bands = t.timeInSpeedBands()
        let total = max(1, bands.reduce(0) { $0 + $1.seconds })
        print("  Speed bands   " + bands.map { b in
            let label = b.lowerMPH == nil ? "<\(b.upperMPH!)" : b.upperMPH == nil ? "≥\(b.lowerMPH!)" : "\(b.lowerMPH!)–\(b.upperMPH!)"
            return String(format: "%@ mph %.0f%%", label, b.seconds / total * 100)
        }.joined(separator: " · "))
        if let m = t.maxSpeedKmh { print("  Max speed     \(mph(Double(m)))") }
        for q: OBDReading.Quantity in [.engineRPM, .coolantTemperature, .intakeAirTemperature, .throttlePosition] {
            let v = t.readings(q).map(\.value)
            guard let lo = v.min(), let hi = v.max(), let first = v.first, let last = v.last else { continue }
            let sample = t.obdReadings.first { $0.reading.quantity == q }!.reading
            print(String(format: "  %-13@ %.0f–%.0f %@ (first %.0f, last %.0f)", sample.name.replacingOccurrences(of: " temperature", with: " temp") as NSString, lo, hi, sample.unit, first, last))
        }
        for e in t.events {
            print(String(format: "  Event         %@ at ~%.0f min%@", e.code.description, e.time / 60, e.speedKmh.map { ", \($0) km/h" } ?? ""))
        }
    }
    print()
}

func printSummary(_ dl: RawDownload) {
    if let id = dl.identity {
        print("CarChip      \(id.modelName ?? "model \(id.productNumber)") (\(id.productNumber)), serial \(id.serialNumber)")
    }
    if let usb = dl.usbID { print("USB          \(usb)") }
    if let c = dl.clock {
        print("Device clock \(c.deviceNow)  (resumed from \(c.clockAtPowerUp), \(c.secondsSincePowerUp) s since power-up)")
    }
    if let corr = dl.clockCorrection {
        let drift = corr.drift()
        let text: String
        switch abs(drift) {
        case ..<60: text = "within a minute of this Mac"
        case ..<3600: text = String(format: "%.0f min %@", abs(drift) / 60, drift > 0 ? "behind" : "ahead")
        case ..<86_400: text = String(format: "%.1f h %@", abs(drift) / 3600, drift > 0 ? "behind" : "ahead")
        default: text = String(format: "%.1f days %@", abs(drift) / 86_400, drift > 0 ? "behind" : "ahead")
        }
        print("Clock drift  \(text)")
    }
    if let m = dl.memory {
        print("Memory       \(m.usedBytes) of \(m.totalBytes) bytes used (\(m.usedPages)/\(m.totalPages) pages)")
        if m.isNearlyFull { print(String(format: "Warning      memory is %.0f%% full; download soon.", m.fractionUsed * 100)) }
    }
    for s in dl.streams {
        let label = s.command == ReadCommand.downloadLog.code ? "log" : "area \(s.payload)"
        print("Stream \(label): \(s.buffer.bytes.count) bytes in \(s.frames.count) frames\(s.note.map { " (\($0))" } ?? "")")
    }
}

func withSession<T: Sendable>(_ body: (CarChipSession, USBDeviceID) async throws -> T) async -> T {
    do {
        let link = try HIDBridgeLink.first()
        let session = CarChipSession(link: link)
        try await session.open()
        do {
            let result = try await body(session, link.usbID)
            await session.close()
            return result
        } catch {
            await session.close()
            throw error
        }
    } catch {
        fail("\(error)")
    }
}

var args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else {
    print("usage: carchip devices | info | settings | download [--dir DIR] | set-clock [--yes] | vin-mode on|off [--yes] | clear-logs [--dir DIR] | decode FILE [--all]")
    exit(2)
}
args.removeFirst()

switch command {
case "devices":
    let attached = HIDDeviceLocator.attachedDevices()
    for d in attached {
        let id = HIDDeviceLocator.usbID(of: d)
        print("\(id)  available  \(KnownDevices.lookup(id)?.note ?? "")")
    }
    for h in HIDDeviceLocator.usbDevicesHeldElsewhere() {
        print("\(h.usbID)  in use by \(h.owner)")
    }
    if attached.isEmpty && HIDDeviceLocator.usbDevicesHeldElsewhere().isEmpty { print("No CarChip found.") }

case "info":
    let (clock, identity, memory) = await withSession { s, _ in
        (try await s.clockReading(), try await s.identity(), try await s.memoryInformation())
    }
    print("Model        \(identity.modelName ?? "unknown") (\(identity.productNumber))")
    print("Serial       \(clock.serialNumber)")
    print("Device clock \(clock.deviceNow)  (resumed from \(clock.clockAtPowerUp), \(clock.secondsSincePowerUp) s since power-up)")
    print("Memory       \(memory.usedBytes) of \(memory.totalBytes) bytes used")
    if memory.isNearlyFull {
        print(String(format: "Warning      memory is %.0f%% full. Download soon: what the CarChip does when full isn't known yet.", memory.fractionUsed * 100))
    }

case "download":
    var dir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    if let i = args.firstIndex(of: "--dir"), i + 1 < args.count { dir = URL(fileURLWithPath: args[i + 1]) }
    let dl = await withSession { s, usbID in
        try await s.downloadEverything(usbID: usbID) { p in
            let pct = p.fraction.map { String(format: " %3.0f%%", $0 * 100) } ?? ""
            FileHandle.standardError.write(Data("\r\(p.command): \(p.bytesReceived) bytes\(pct)   ".utf8))
        }
    }
    FileHandle.standardError.write(Data("\n".utf8))
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appendingPathComponent(dl.suggestedFileName)
    do { try dl.write(to: url) } catch { fail("Couldn't save \(url.path): \(error)") }
    printSummary(dl)
    print("Saved        \(url.path)\n")
    printTrips(dl.logRecords)
    printRecords(dl.logRecords, correction: dl.clockCorrection)

case "settings":
    let (st, cfg) = await withSession { s, _ in (try await s.settings(), try await s.configuration()) }
    print("Recording slots")
    for (i, slot) in cfg.slots.enumerated() {
        let every = slot.intervalSeconds == 1 ? "second" : "\(slot.intervalSeconds) s"
        print("  \(i + 1)  " + slot.name.padding(toLength: 24, withPad: " ", startingAt: 0) + String(format: "PID %02X  every ", slot.pid) + every)
    }
    let t = cfg.thresholds
    print("Speed bands  \(t.speedBandsMPH.map(String.init).joined(separator: " / ")) mph")
    func g(_ v: Double) -> String { String(format: "%.1f m/s² (%.2f g)", v, Configuration.Thresholds.g(v)) }
    print("Braking      hard \(g(t.hardBraking)), extreme \(g(t.extremeBraking))")
    print("Acceleration hard \(g(t.hardAcceleration)), extreme \(g(t.extremeAcceleration))")
    print("LED          \(st.ledEnabled ? "on (diagnostic blink patterns)" : "off")")
    print("Alarm        \(st.alarmEnabled ? "on" : "off")")
    print("VIN mode     \(st.vinModeEnabled ? "on (VIN logged before each trip)" : "off")")
    print("Car type     \(st.carType == 0 ? "normal" : "anomalous vehicle #\(st.carType)")")
    print("Anomalous vehicle detected  \(st.anomalousVehicleDetected ? "yes" : "no")")

case "vin-mode":
    guard let arg = args.first, arg == "on" || arg == "off" else { fail("usage: carchip vin-mode on|off [--yes]") }
    let enable = arg == "on"
    let skipPrompt = args.contains("--yes")
    let result: Bool? = await withSession { s, _ in
        let before = try await s.settings().vinModeEnabled
        print("VIN mode is \(before ? "on" : "off").")
        if before == enable { return before }
        let command = WriteCommand.setVINMode(enable)
        print(command.effect)
        if !skipPrompt {
            print("Type 'set' to confirm: ", terminator: "")
            guard readLine()?.trimmingCharacters(in: .whitespaces) == "set" else { return nil }
        }
        try await s.unsafeWrite(command)
        return try await s.settings().vinModeEnabled
    }
    guard let result else { print("Cancelled; nothing was changed."); exit(0) }
    print(result == enable ? "VIN mode is now \(result ? "on" : "off")." : "Warning: VIN mode still reads \(result ? "on" : "off").")

case "set-slot":
    guard args.count >= 3, let n = Int(args[0]), (2...5).contains(n), let pid = UInt8(args[1], radix: 16),
          let seconds = Int(args[2]), let byte = Configuration.writableIntervalBytes.first(where: { Int($0) * 5 == seconds }) else {
        fail("usage: carchip set-slot N(2-5) PID(hex) SECONDS(5|10|20|30|60) [--yes]")
    }
    let skipPrompt = args.contains("--yes")
    let result: (Configuration, Configuration)? = await withSession { s, _ in
        let current = try await s.configuration()
        var new = current
        new.slots[n - 1] = Configuration.Slot(pid: pid, intervalByte: byte)
        let old = current.slots[n - 1]
        print("Slot \(n) now: \(old.name), interval byte \(old.intervalByte) (\(old.intervalSeconds) s as read)")
        print("Change to:  \(new.slots[n - 1].name), interval byte \(byte) (\(seconds) s if intervals are 5-second units)")
        print("Writes the recording configuration and reads it back. Logged trips are not erased.")
        try new.validateChange(from: current)
        if !skipPrompt {
            print("Type 'set' to confirm: ", terminator: "")
            guard readLine()?.trimmingCharacters(in: .whitespaces) == "set" else { return nil }
        }
        let stored = try await s.unsafeWriteConfiguration(new)
        return (current, stored)
    }
    guard let (before, after) = result else { print("Cancelled; nothing was changed."); exit(0) }
    print("Written and verified.")
    for (i, (a, b)) in zip(before.slots, after.slots).enumerated() where a != b {
        print("  slot \(i + 1): \(a.name) byte \(a.intervalByte) → \(b.name) byte \(b.intervalByte)")
    }

case "set-clock":
    // The first (and so far only) write command. Asks before changing the device.
    let skipPrompt = args.contains("--yes")
    let result: (before: ClockReading, target: DeviceTimestamp, after: ClockReading)? = await withSession { s, _ in
        let before = try await s.clockReading()
        let target = DeviceTimestamp(date: Date())
        let command = WriteCommand.setClock(to: target)
        print("Device clock now  \(before.deviceNow)")
        print("Will set it to    \(target)  (this Mac's local time, \(TimeZone.current.identifier))")
        print(command.effect)
        if !skipPrompt {
            print("Type 'set' to confirm: ", terminator: "")
            guard readLine()?.trimmingCharacters(in: .whitespaces) == "set" else { return nil }
        }
        // Re-take the time so typing doesn't make it late.
        let finalTarget = skipPrompt ? target : DeviceTimestamp(date: Date())
        try await s.unsafeWrite(.setClock(to: finalTarget))
        try await Task.sleep(for: .milliseconds(300))
        return (before, finalTarget, try await s.clockReading())
    }
    guard let result else { print("Cancelled; nothing was changed."); exit(0) }
    let drift = result.after.deviceNow.floatingDate.timeIntervalSince(result.target.floatingDate)
    print("Device clock now  \(result.after.deviceNow)  (resumes from \(result.after.clockAtPowerUp), \(result.after.secondsSincePowerUp) s counted)")
    print(abs(drift) <= 5 ? "Clock set." : String(format: "Warning: device reads %.0f s away from the time sent.", drift))

case "clear-logs":
    // Erasing is two steps: a fresh download that is saved and verified, then a typed confirmation.
    // There is deliberately no --yes.
    var dir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    if let i = args.firstIndex(of: "--dir"), i + 1 < args.count { dir = URL(fileURLWithPath: args[i + 1]) }
    let outcome: (VerifiedArchive, MemoryInfo)? = await withSession { s, usbID in
        let verified = try await s.prepareClear(usbID: usbID, folder: dir) { p in
            let pct = p.fraction.map { String(format: " %3.0f%%", $0 * 100) } ?? ""
            FileHandle.standardError.write(Data("\r\(p.command): \(p.bytesReceived) bytes\(pct)   ".utf8))
        }
        FileHandle.standardError.write(Data("\n".utf8))
        print("Verified     \(verified.url.path)")
        print("             \(verified.tripCount) trip\(verified.tripCount == 1 ? "" : "s"), \(verified.logBytes) bytes; saved copy read back and matches the CarChip")
        print(VerifiedArchive.clearEffect + " This can't be undone on the device.")
        print("Type 'erase' to erase the CarChip's memory: ", terminator: "")
        guard readLine()?.trimmingCharacters(in: .whitespaces) == "erase" else { return nil }
        return (verified, try await s.clearLogs(after: verified))
    }
    guard let (verified, after) = outcome else { print("Cancelled; nothing was erased. The verified download is kept."); exit(0) }
    print("Erased       CarChip memory now \(after.usedBytes) of \(after.totalBytes) bytes used")
    print("Kept         every trip in \(verified.url.lastPathComponent)")

case "decode":
    guard let path = args.first else { fail("usage: carchip decode FILE") }
    let url = URL(fileURLWithPath: path)
    if path.hasSuffix(".bin") {
        guard let data = FileManager.default.contents(atPath: path) else { fail("Can't read \(path)") }
        printRecords(LogParser.parse([UInt8](data)), correction: nil)
    } else {
        do {
            let dl = try RawDownload.read(from: url)
            printSummary(dl)
            print()
            printTrips(dl.logRecords)
            printRecords(dl.logRecords, correction: dl.clockCorrection)
        } catch { fail("Can't read \(path): \(error)") }
    }

default:
    fail("unknown command \(command)")
}
