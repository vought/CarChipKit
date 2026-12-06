import Foundation

/// A trip together with the download it came from.
public struct CatalogedTrip: Sendable, Identifiable {
    /// Stable identity across downloads (see `TripCatalog.identity(of:)`).
    public var id: String
    public var trip: Trip
    /// The download file the trip was taken from (the newest one that contains it).
    public var source: URL?
    public var downloadedAt: Date
}

/// Every trip across every saved download, without duplicates.
///
/// Each download holds the CarChip's whole log at that moment, so the same trip normally
/// appears in many downloads. If the CarChip's memory is ever cleared or overwritten, older
/// trips survive only in older downloads; merging keeps them all.
public enum TripCatalog {
    /// Trips are identified by what the CarChip logged about them, which doesn't change between
    /// downloads: start time, logged duration, and sample counts.
    public static func identity(of t: Trip) -> String {
        let start = t.start?.description ?? "no-start"
        return "\(start)|\(t.durationSeconds ?? -1)|\(t.speeds.count)|\(t.obdReadings.count)"
    }

    /// Merges trips from all downloads. When a trip appears in several, the newest download's
    /// copy is kept. Result is newest trip first; trips without a start time come last.
    public static func merge(_ downloads: [(source: URL?, download: RawDownload)]) -> [CatalogedTrip] {
        var byID: [String: CatalogedTrip] = [:]
        for (source, dl) in downloads.sorted(by: { $0.download.startedAt < $1.download.startedAt }) {
            for trip in TripExtractor.trips(from: dl.logRecords) {
                let id = identity(of: trip)
                byID[id] = CatalogedTrip(id: id, trip: trip, source: source, downloadedAt: dl.startedAt)
            }
        }
        return byID.values.sorted { a, b in
            switch (a.trip.start, b.trip.start) {
            case let (x?, y?): return x > y
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return a.downloadedAt > b.downloadedAt
            }
        }
    }
}

extension MemoryInfo {
    /// Fraction of log memory used (0–1).
    public var fractionUsed: Double { totalPages > 0 ? Double(usedPages) / Double(totalPages) : 0 }

    /// Above this, the app and CLI warn to download soon. What the CarChip does when its memory
    /// is completely full (stop logging, or overwrite the oldest data) isn't known yet.
    public static let warningFraction = 0.75

    public var isNearlyFull: Bool { fractionUsed >= MemoryInfo.warningFraction }
}
