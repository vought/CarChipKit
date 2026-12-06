import Foundation

// Clearing the CarChip's log memory (command 0b), guarded so data can't be lost:
//   1. prepareClear: download everything, save the archive, read it back, re-decode it and
//      compare byte for byte. Returns a VerifiedArchive.
//   2. clearLogs(after:): only with a VerifiedArchive under 10 minutes old, and only if the
//      CarChip's memory hasn't changed since. Sends 0b, then reads memory info to confirm.
// The clear command itself is internal: there is no other way to send it.
// The accident log (command 13) is not touched.

extension WriteCommand {
    /// `55 0b 04 00 0f f0 ff`: Davis SDK ClearLogs (CarChip.dll 1.7). The payload is fixed.
    static let clearLogs: WriteCommand = {
        var c = WriteCommand(code: 0x0b, payload: [0x00, 0x0f, 0xf0, 0xff], name: "clear logs",
                             effect: "Erases all trips, events and trouble-code logs on the CarChip. The accident log is not affected.")
        c.timeout = .seconds(8)   // the SDK waits 8 s
        return c
    }()
}

/// A download that has been saved, read back and checked; the only ticket to clearing.
public struct VerifiedArchive: Sendable {
    public let url: URL
    public let download: RawDownload
    public let tripCount: Int
    public let logBytes: Int
    public let verifiedAt: Date
    /// Memory information read after the download (the download itself adds a record).
    public let memoryAfterDownload: MemoryInfo
    /// The device this archive came from.
    public let serialNumber: SerialNumber?

    /// What clearing does, for confirmation prompts.
    public static var clearEffect: String { WriteCommand.clearLogs.effect }

    /// How long a verification stays valid.
    public static let validity: TimeInterval = 10 * 60
}

public enum ClearError: Error, Equatable, Sendable, CustomStringConvertible {
    case archiveMismatch(String)
    case staleVerification
    case differentDevice
    case newDataSinceDownload
    case notCleared(usedPages: Int)

    public var description: String {
        switch self {
        case .archiveMismatch(let s): return "The saved download didn't verify (\(s)). Nothing was erased."
        case .staleVerification: return "The verified download is more than 10 minutes old. Download again before clearing. Nothing was erased."
        case .differentDevice: return "The verified download is from a different CarChip. Nothing was erased."
        case .newDataSinceDownload: return "The CarChip recorded more data after the download. Download again before clearing. Nothing was erased."
        case .notCleared(let p): return "The CarChip still reports \(p) pages in use after clearing."
        }
    }
}

extension CarChipSession {
    /// Step 1: downloads everything, saves it to `folder`, and verifies the saved file.
    public func prepareClear(usbID: USBDeviceID?, folder: URL,
                             progress: (@Sendable (DownloadProgress) -> Void)? = nil) async throws -> VerifiedArchive {
        let dl = try await downloadEverything(usbID: usbID, progress: progress)
        let memoryAfter = try await memoryInformation()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(dl.suggestedFileName)
        try dl.write(to: url)

        // Read the file back and compare everything that matters.
        let back: RawDownload
        do { back = try RawDownload.read(from: url) } catch { throw ClearError.archiveMismatch("couldn't read it back: \(error)") }
        guard let original = dl.logBuffer, back.logBuffer == original else { throw ClearError.archiveMismatch("log bytes differ") }
        guard back.streams.count == dl.streams.count,
              zip(back.streams, dl.streams).allSatisfy({ $0.buffer == $1.buffer && $0.frames == $1.frames }) else {
            throw ClearError.archiveMismatch("downloaded frames differ")
        }
        let records = LogParser.parse(original)
        guard records.flatMap(\.bytes) == original else { throw ClearError.archiveMismatch("log didn't re-decode byte for byte") }
        let trips = TripExtractor.trips(from: back.logRecords)
        guard trips.count == TripExtractor.trips(from: records).count else { throw ClearError.archiveMismatch("trip count differs") }

        return VerifiedArchive(url: url, download: back, tripCount: trips.count, logBytes: original.count,
                               verifiedAt: Date(), memoryAfterDownload: memoryAfter,
                               serialNumber: back.clock?.serialNumber)
    }

    /// Step 2: erases the CarChip's log memory. Only after `prepareClear` on this same device,
    /// within 10 minutes, with no new data recorded since. Call only after the user confirms.
    /// Returns memory information read after clearing.
    @discardableResult
    public func clearLogs(after verified: VerifiedArchive, now: Date = Date()) async throws -> MemoryInfo {
        guard now.timeIntervalSince(verified.verifiedAt) <= VerifiedArchive.validity else { throw ClearError.staleVerification }
        let clock = try await clockReading()
        guard verified.serialNumber == nil || clock.serialNumber == verified.serialNumber else { throw ClearError.differentDevice }
        let before = try await memoryInformation()
        guard before.usedPages == verified.memoryAfterDownload.usedPages else { throw ClearError.newDataSinceDownload }

        try await unsafeWrite(.clearLogs)

        let after = try await memoryInformation()
        // The CarChip may immediately log a record or two (e.g. the clear itself); anything
        // beyond a couple of pages means it didn't clear.
        guard after.usedPages <= 2 else { throw ClearError.notCleared(usedPages: after.usedPages) }
        return after
    }
}
