import Foundation
import Testing
@testable import CarChipKit

/// The guarded clear, against a simulated CarChip. Nothing here touches a real device.
@Suite struct ClearLogsTests {
    static let clearRequest = Frame(code: 0x0b, payload: [0x00, 0x0f, 0xf0, 0xff]).encoded
    static let ack = Fixtures.report("55 0e 00 ef")

    static func reply(_ payload: [UInt8]) -> [UInt8] {
        var f: [UInt8] = [0x55, 0x0e, UInt8(payload.count)] + payload
        f.append(CRC8.j1850(f))
        return Fixtures.report(f.map { String(format: "%02x", $0) }.joined(separator: " "))
    }
    /// Memory information reply: 264-byte pages × 2032, `used` pages in use.
    static func memory(_ used: Int) -> [UInt8] { reply([0x08, 0x01, 0xf0, 0x07, UInt8(used & 0xff), UInt8(used >> 8)]) }

    /// A simulated CarChip whose memory replies come in the given order.
    static func link(memory: [Int], clocks: [[UInt8]] = [Fixtures.replySerialAndTime]) -> SequencedLink {
        SequencedLink(script: [
            Fixtures.requestSerialAndTime: clocks.map { [$0] },
            Fixtures.requestIdentity: [[Fixtures.replyIdentity]],
            Fixtures.requestMemory: memory.map { [Self.memory($0)] },
            Fixtures.requestConfiguration: [[Fixtures.replyConfiguration]],
            Fixtures.requestLog: [Fixtures.logReports],
            Fixtures.requestArea0: [[Fixtures.replyArea0]],
            Fixtures.requestArea2: [[Fixtures.replyArea2]],
            clearRequest: [[ack]],
        ])
    }

    static func folder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("carchip-clear-\(UUID().uuidString)")
    }

    @Test func prepareSavesAndVerifiesTheArchive() async throws {
        let dir = Self.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let link = Self.link(memory: [2, 2])
        let session = CarChipSession(link: link)
        try await session.open()
        let verified = try await session.prepareClear(usbID: nil, folder: dir)
        #expect(FileManager.default.fileExists(atPath: verified.url.path))
        #expect(verified.logBytes == Fixtures.logBuffer.count)
        #expect(try RawDownload.read(from: verified.url).logBuffer == Fixtures.logBuffer)
        #expect(!link.written.contains(Self.clearRequest))   // preparing never clears
    }

    @Test func clearsOnlyAfterVerificationAndChecksMemory() async throws {
        let dir = Self.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        // download, after download, before clear: 40 pages; after clear: 1.
        let link = Self.link(memory: [40, 40, 40, 1])
        let session = CarChipSession(link: link)
        try await session.open()
        let verified = try await session.prepareClear(usbID: nil, folder: dir)
        let after = try await session.clearLogs(after: verified)
        #expect(after.usedPages == 1)
        #expect(link.written.filter { $0 == Self.clearRequest }.count == 1)
        // The clear is the second-to-last thing sent; memory is read right after.
        #expect(link.written.suffix(2) == [Self.clearRequest, Fixtures.requestMemory])
    }

    @Test func refusesStaleVerification() async throws {
        let dir = Self.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let link = Self.link(memory: [40])
        let session = CarChipSession(link: link)
        try await session.open()
        let verified = try await session.prepareClear(usbID: nil, folder: dir)
        await #expect(throws: ClearError.staleVerification) {
            try await session.clearLogs(after: verified, now: verified.verifiedAt.addingTimeInterval(11 * 60))
        }
        #expect(!link.written.contains(Self.clearRequest))
    }

    @Test func refusesWhenNewDataArrived() async throws {
        let dir = Self.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let link = Self.link(memory: [40, 40, 41])
        let session = CarChipSession(link: link)
        try await session.open()
        let verified = try await session.prepareClear(usbID: nil, folder: dir)
        await #expect(throws: ClearError.newDataSinceDownload) { try await session.clearLogs(after: verified) }
        #expect(!link.written.contains(Self.clearRequest))
    }

    @Test func refusesADifferentDevice() async throws {
        let dir = Self.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        var other = Array(Fixtures.replySerialAndTime[3..<16])
        other[3] = 0x44   // serial N-0120-D
        let link = Self.link(memory: [40], clocks: [Fixtures.replySerialAndTime, Self.reply(other)])
        let session = CarChipSession(link: link)
        try await session.open()
        let verified = try await session.prepareClear(usbID: nil, folder: dir)
        await #expect(throws: ClearError.differentDevice) { try await session.clearLogs(after: verified) }
        #expect(!link.written.contains(Self.clearRequest))
    }

    @Test func reportsWhenMemoryDidNotClear() async throws {
        let dir = Self.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let link = Self.link(memory: [40, 40, 40, 40])
        let session = CarChipSession(link: link)
        try await session.open()
        let verified = try await session.prepareClear(usbID: nil, folder: dir)
        await #expect(throws: ClearError.notCleared(usedPages: 40)) { try await session.clearLogs(after: verified) }
    }

    @Test func clearCommandMatchesTheSDK() {
        #expect(WriteCommand.clearLogs.request.encoded == Self.clearRequest)
        #expect(Self.clearRequest.prefix(7) == [0x55, 0x0b, 0x04, 0x00, 0x0f, 0xf0, 0xff])
    }
}
