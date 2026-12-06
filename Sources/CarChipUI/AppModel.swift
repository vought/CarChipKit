import Foundation
import Observation
import CarChipKit

/// Whether a CarChip can be reached right now.
public enum DeviceAvailability: Equatable, Sendable {
    case none
    case available(USBDeviceID)
    /// Attached but held by another process (e.g. UTM).
    case inUse(owner: String)
    /// This platform can't talk to the device (iOS): archives only.
    case unsupported
}

/// How the UI reaches a CarChip. The macOS app passes a USB implementation;
/// iOS passes none and works from downloaded archives.
public protocol DeviceConnector: Sendable {
    func availability() -> DeviceAvailability
    func openSession() async throws -> (CarChipSession, USBDeviceID)
}

/// Everything read from the device in one refresh.
public struct DeviceSnapshot: Sendable {
    public var usbID: USBDeviceID
    public var identity: IdentityInfo
    public var clock: ClockReading
    public var clockReadAt: Date
    public var memory: MemoryInfo
    public var settings: DeviceSettings
    public var configuration: Configuration
}

/// One saved download (.carchip.json).
public struct ArchiveItem: Identifiable, Sendable {
    public var id: URL { url }
    public var url: URL
    public var download: RawDownload
    public var trips: [Trip]
}

@MainActor @Observable
public final class AppModel {
    public let connector: (any DeviceConnector)?
    public private(set) var availability: DeviceAvailability = .none
    public private(set) var snapshot: DeviceSnapshot?
    public private(set) var archives: [ArchiveItem] = []
    /// Every trip from every download, de-duplicated, newest first.
    public private(set) var allTrips: [CatalogedTrip] = []
    public var archiveFolder: URL {
        didSet { UserDefaults.standard.set(archiveFolder.path, forKey: "archiveFolder"); reloadArchives() }
    }

    /// What the device is doing, for spinners and progress.
    public private(set) var activity: String?
    public private(set) var progress: Double?
    public var lastError: String?
    public var lastMessage: String?

    public init(connector: (any DeviceConnector)?) {
        self.connector = connector
        let saved = UserDefaults.standard.string(forKey: "archiveFolder").map { URL(fileURLWithPath: $0) }
        archiveFolder = saved ?? AppModel.defaultFolder()
        reloadArchives()
        refreshAvailability()
    }

    static func defaultFolder() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        #if os(macOS)
        let repoCaptures = docs.appendingPathComponent("CarChipKit/Captures")
        if FileManager.default.fileExists(atPath: repoCaptures.path) { return repoCaptures }
        #endif
        return docs.appendingPathComponent("CarChip Downloads")
    }

    /// The newest download holds the device's whole log, so its trips are the full history.
    public var latestArchive: ArchiveItem? { archives.first }

    public var isBusy: Bool { activity != nil }

    // MARK: Archives

    public func reloadArchives() {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: archiveFolder, includingPropertiesForKeys: nil)) ?? []
        archives = files
            .filter { $0.lastPathComponent.hasSuffix(RawDownload.fileExtension) }
            .compactMap { url in
                guard let dl = try? RawDownload.read(from: url) else { return nil }
                return ArchiveItem(url: url, download: dl, trips: TripExtractor.trips(from: dl.logRecords))
            }
            .sorted { $0.download.startedAt > $1.download.startedAt }
        allTrips = TripCatalog.merge(archives.map { ($0.url, $0.download) })
    }

    /// Copies downloads (e.g. from the Files app or AirDrop) into the archive folder.
    public func importArchives(_ urls: [URL]) {
        var imported = 0
        do {
            try FileManager.default.createDirectory(at: archiveFolder, withIntermediateDirectories: true)
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                _ = try RawDownload.read(from: url)    // only accept files that decode
                let dest = archiveFolder.appendingPathComponent(url.lastPathComponent)
                if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
                try FileManager.default.copyItem(at: url, to: dest)
                imported += 1
            }
            lastMessage = "Imported \(imported) download\(imported == 1 ? "" : "s")."
        } catch {
            lastError = "Couldn't import: \(error.localizedDescription)"
        }
        reloadArchives()
    }

    // MARK: Device

    public func refreshAvailability() {
        availability = connector?.availability() ?? .unsupported
    }

    /// Reads identity, clock, memory, settings and configuration. Read-only.
    public func refreshDevice() async {
        await run("Reading the CarChip") { session, usbID in
            let clock = try await session.clockReading()
            let readAt = Date()
            self.snapshot = DeviceSnapshot(
                usbID: usbID,
                identity: try await session.identity(),
                clock: clock, clockReadAt: readAt,
                memory: try await session.memoryInformation(),
                settings: try await session.settings(),
                configuration: try await session.configuration())
        }
    }

    /// Downloads everything and saves an archive. The device logs a Download record.
    public func download() async {
        await run("Downloading") { session, usbID in
            let dl = try await session.downloadEverything(usbID: usbID) { p in
                Task { @MainActor in self.progress = p.fraction }
            }
            try FileManager.default.createDirectory(at: self.archiveFolder, withIntermediateDirectories: true)
            let url = self.archiveFolder.appendingPathComponent(dl.suggestedFileName)
            try dl.write(to: url)
            self.reloadArchives()
            self.lastMessage = "Saved \(url.lastPathComponent)"
        }
        await refreshDevice()
    }

    /// Writes: each is called only after the user confirms in the UI.
    public func setClockToNow() async {
        await run("Setting the clock") { session, _ in
            try await session.unsafeWrite(.setClock(to: DeviceTimestamp(date: Date())))
            self.lastMessage = "Clock set to this Mac's time."
        }
        await refreshDevice()
    }

    public func setVINMode(_ on: Bool) async {
        await run("Changing VIN mode") { session, _ in
            try await session.unsafeWrite(.setVINMode(on))
            self.lastMessage = "VIN mode is now \(on ? "on" : "off")."
        }
        await refreshDevice()
    }

    public func writeConfiguration(_ config: Configuration) async {
        await run("Writing configuration") { session, _ in
            try await session.unsafeWriteConfiguration(config)
            self.lastMessage = "Configuration saved and verified."
        }
        await refreshDevice()
    }

    // MARK: Clearing the CarChip's memory

    /// A verified download waiting for the user's final confirmation before erasing.
    public private(set) var pendingClear: VerifiedArchive?

    /// Step 1 of erasing: a fresh download, saved, read back and verified. Erases nothing.
    public func prepareClear() async {
        pendingClear = nil
        await run("Downloading and verifying before erasing") { session, usbID in
            let verified = try await session.prepareClear(usbID: usbID, folder: self.archiveFolder) { p in
                Task { @MainActor in self.progress = p.fraction }
            }
            self.reloadArchives()
            self.pendingClear = verified
        }
    }

    /// Step 2: erases the CarChip's trip log. Only called from the final confirmation.
    /// Takes the pending verification synchronously, so dismissing the alert can't cancel it.
    public func confirmClear() {
        guard let verified = pendingClear else { return }
        pendingClear = nil
        Task { await erase(after: verified) }
    }

    private func erase(after verified: VerifiedArchive) async {
        await run("Erasing the CarChip's memory") { session, _ in
            let after = try await session.clearLogs(after: verified)
            self.lastMessage = "CarChip memory erased (\(after.usedPages) of \(after.totalPages) pages in use). Every trip is kept in \(verified.url.lastPathComponent)."
        }
        await refreshDevice()
    }

    public func cancelClear() {
        pendingClear = nil
        lastMessage = "Nothing was erased. The verified download is kept."
    }

    private func run(_ label: String, _ body: @escaping (CarChipSession, USBDeviceID) async throws -> Void) async {
        guard let connector, activity == nil else { return }
        activity = label
        progress = nil
        lastError = nil
        defer { activity = nil; progress = nil; refreshAvailability() }
        do {
            let (session, usbID) = try await connector.openSession()
            do {
                try await body(session, usbID)
                await session.close()
            } catch {
                await session.close()
                throw error
            }
        } catch {
            lastError = "\(error)"
        }
    }
}
