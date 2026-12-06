import Foundation

/// Bytes stored as a hex string in JSON, so archives stay readable and diffable.
public struct HexBytes: Hashable, Sendable, Codable, CustomStringConvertible {
    public var bytes: [UInt8]
    public init(_ bytes: [UInt8]) { self.bytes = bytes }

    public var description: String { bytes.map { String(format: "%02x", $0) }.joined(separator: " ") }

    public init(from decoder: Decoder) throws {
        let s = try decoder.singleValueContainer().decode(String.self).replacingOccurrences(of: " ", with: "")
        guard s.count % 2 == 0 else { throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "odd hex length")) }
        var out: [UInt8] = []
        out.reserveCapacity(s.count / 2)
        var idx = s.startIndex
        while idx < s.endIndex {
            let next = s.index(idx, offsetBy: 2)
            guard let b = UInt8(s[idx..<next], radix: 16) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "bad hex"))
            }
            out.append(b)
            idx = next
        }
        bytes = out
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(description)
    }
}

/// Everything read from a device in one download, stored raw before any parsing.
/// Decoded views are computed, so a parser fix only needs a re-parse.
public struct RawDownload: Codable, Sendable {
    public static let currentFormatVersion = 1

    public struct StreamDump: Codable, Sendable {
        public var command: UInt8
        public var payload: HexBytes
        /// Reply frames exactly as received (encoded, including CRC).
        public var frames: [HexBytes]
        /// Frame payloads joined: the log buffer.
        public var buffer: HexBytes
        /// Set when the device answered with something other than a stream (e.g. area 00's code 10).
        public var note: String?
    }

    public var formatVersion = RawDownload.currentFormatVersion
    public var id = UUID()
    public var library = CarChipKitVersion.string
    public var usbID: USBDeviceID?
    public var startedAt: Date
    public var finishedAt: Date?

    /// Raw reply payloads.
    public var clockReply: HexBytes?
    /// Mac time when the clock reply arrived; pairs with it for `clockCorrection`.
    public var clockReadAt: Date?
    public var identityReply: HexBytes?
    public var memoryReply: HexBytes?
    /// Raw `01` configuration reply (added after format 1's first files; optional).
    public var configurationReply: HexBytes?
    public var streams: [StreamDump] = []

    public init(usbID: USBDeviceID?, startedAt: Date = Date()) {
        self.usbID = usbID
        self.startedAt = startedAt
    }

    // MARK: Decoded views (computed; never stored)

    public var clock: ClockReading? { clockReply.flatMap { try? ClockReading(payload: $0.bytes) } }
    public var identity: IdentityInfo? { identityReply.flatMap { try? IdentityInfo(payload: $0.bytes) } }
    public var memory: MemoryInfo? { memoryReply.flatMap { try? MemoryInfo(payload: $0.bytes) } }
    public var configuration: Configuration? { configurationReply.flatMap { try? Configuration(payload: $0.bytes) } }

    public var clockCorrection: ClockCorrection? {
        guard let clock, let clockReadAt else { return nil }
        return ClockCorrection(deviceTime: clock.deviceNow, realTime: clockReadAt)
    }

    /// The main log buffer (command 03).
    public var logBuffer: [UInt8]? { streams.first { $0.command == ReadCommand.downloadLog.code }?.buffer.bytes }

    public var logRecords: [LogRecord] { logBuffer.map(LogParser.parse) ?? [] }

    // MARK: Files

    public static let fileExtension = "carchip.json"

    public func write(to url: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(self).write(to: url, options: .atomic)
    }

    public static func read(from url: URL) throws -> RawDownload {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try dec.decode(RawDownload.self, from: Data(contentsOf: url))
    }

    /// Suggested file name, e.g. `CarChip N-0120-C 2026-11-26 112233.carchip.json`.
    public var suggestedFileName: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HHmmss"
        let serial = identity?.serialNumber.description ?? clock?.serialNumber.description ?? "unknown"
        return "CarChip \(serial) \(f.string(from: startedAt)).\(RawDownload.fileExtension)"
    }
}

public enum CarChipKitVersion {
    public static let string = "CarChipKit 0.1.0"
}

extension CarChipSession {
    /// Reads clock, identity, memory, the main log and the secondary areas into a `RawDownload`.
    /// Note: the main log download makes the device append a Download record.
    public func downloadEverything(usbID: USBDeviceID?,
                                   progress: (@Sendable (DownloadProgress) -> Void)? = nil) async throws -> RawDownload {
        var dl = RawDownload(usbID: usbID)
        dl.clockReply = HexBytes(try await send(.serialNumberAndTime).payload)
        dl.clockReadAt = Date()
        dl.identityReply = HexBytes(try await send(.identity).payload)
        let memoryPayload = try await send(.memoryInformation).payload
        dl.memoryReply = HexBytes(memoryPayload)
        dl.configurationReply = HexBytes(try await send(.configuration).payload)
        let expected = (try? MemoryInfo(payload: memoryPayload))?.usedBytes

        var commands: [ReadCommand] = [.downloadLog]
        commands += LogArea.allCases.map { ReadCommand.downloadArea($0) }
        for command in commands {
            do {
                let r = try await stream(command, expectedBytes: command == .downloadLog ? expected : nil, progress: progress)
                dl.streams.append(.init(command: command.code, payload: HexBytes(command.payload),
                                        frames: r.frames.map { HexBytes($0.encoded) }, buffer: HexBytes(r.buffer)))
            } catch CarChipError.unexpectedReply(_, _, let frame) where command != .downloadLog {
                // Observed for area 00: code 10, no data. Keep it rather than fail the whole download.
                dl.streams.append(.init(command: command.code, payload: HexBytes(command.payload),
                                        frames: [HexBytes(frame.encoded)], buffer: HexBytes([]),
                                        note: String(format: "replied with code %02x instead of a stream", frame.code)))
            }
        }
        dl.finishedAt = Date()
        return dl
    }
}
