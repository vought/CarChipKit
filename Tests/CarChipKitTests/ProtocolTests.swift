import Testing
@testable import CarChipKit

@Suite struct ProtocolTests {
    @Test func crcMatchesSDKProbeAndCapturedRequests() {
        #expect(CRC8.j1850(hex("55 02 00")) == 0x98)
        #expect(CRC8.j1850(hex("55 15 00")) == 0xd5)
        #expect(CRC8.j1850(hex("55 06 01 02")) == 0x48)
    }

    @Test func requestsEncodeExactlyAsCaptured() {
        #expect(ReadCommand.serialNumberAndTime.request.encoded == Fixtures.requestSerialAndTime)
        #expect(ReadCommand.identity.request.encoded == Fixtures.requestIdentity)
        #expect(ReadCommand.memoryInformation.request.encoded == Fixtures.requestMemory)
        #expect(ReadCommand.downloadLog.request.encoded == Fixtures.requestLog)
        #expect(ReadCommand.downloadArea(.area0).request.encoded == Fixtures.requestArea0)
        #expect(ReadCommand.downloadArea(.accident).request.encoded == Fixtures.requestArea2)
    }

    @Test func decoderSkipsReportPadding() throws {
        var d = FrameDecoder()
        let frames = d.feed(Fixtures.replySerialAndTime)
        #expect(frames.count == 1)
        #expect(try frames[0].get().code == 0x0e)
        #expect(try frames[0].get().payload.count == 13)
        #expect(d.isIdle)
    }

    @Test func decoderHandlesFramesSplitAcrossChunks() throws {
        var d = FrameDecoder()
        let bytes = Fixtures.replyIdentity
        #expect(d.feed(bytes[0..<5]).isEmpty)
        let rest = d.feed(bytes[5...])
        #expect(rest.count == 1)
        #expect(try rest[0].get().payload.count == 16)
    }

    @Test func decoderReportsBadChecksumAndRecovers() {
        var d = FrameDecoder()
        var corrupt = Fixtures.replyMemory
        corrupt[5] ^= 0xff
        let out = d.feed(corrupt + Fixtures.replyMemory)
        #expect(out.count == 2)
        if case .failure(.badChecksum) = out[0] {} else { Issue.record("expected checksum failure") }
        #expect((try? out[1].get()) != nil)
    }

    @Test func noReadCommandUsesAWriteCode() {
        let reads: [ReadCommand] = [.serialNumberAndTime, .identity, .memoryInformation, .downloadLog,
                                    .downloadArea(.area0), .downloadArea(.accident)]
        for r in reads { #expect(!WriteCommandCodes.all.contains(r.code)) }
    }

    @Test func bothUSBIDsAreKnown() {
        let ids = Set(KnownDevices.hidBridgeIDs)
        #expect(ids.contains(USBDeviceID(vendorID: 0x1b87, productID: 0x0001)))
        #expect(ids.contains(USBDeviceID(vendorID: 0x04b4, productID: 0x5500)))
    }
}

@Suite struct ReplyTests {
    private func payload(_ report: [UInt8]) -> [UInt8] {
        var d = FrameDecoder()
        return try! d.feed(report)[0].get().payload
    }

    @Test func clockReading() throws {
        let c = try ClockReading(payload: payload(Fixtures.replySerialAndTime))
        #expect(c.serialNumber.description == "N-0120-C")
        #expect(c.clockAtPowerUp == DeviceTimestamp(year: 2023, month: 1, day: 22, hour: 14, minute: 54, second: 45))
        #expect(c.secondsSincePowerUp == 1383)
        #expect(c.deviceNow == DeviceTimestamp(year: 2023, month: 1, day: 22, hour: 15, minute: 17, second: 48))
    }

    @Test func identity() throws {
        let i = try IdentityInfo(payload: payload(Fixtures.replyIdentity))
        #expect(i.serialNumber.description == "N-0120-C")
        #expect(i.productNumber == "8226")
        #expect(i.modelName == "CarChip Pro")
        #expect(i.versionBytes == hex("1e 04 03 00 04 03 15 04"))
    }

    @Test func memory() throws {
        let m = try MemoryInfo(payload: payload(Fixtures.replyMemory))
        #expect(m.pageSize == 264)
        #expect(m.totalPages == 2032)
        #expect(m.usedPages == 2)
        #expect(m.usedBytes == 528)
        #expect(m.totalBytes == 536_448)
    }

    @Test func shortRepliesThrow() {
        #expect(throws: ReplyDecodingError.self) { try MemoryInfo(payload: [1, 2]) }
    }

    @Test func invalidBCDClockIsRejected() {
        #expect(DeviceTimestamp(bcd: hex("99 99 99 99 99 99 99")) == nil)
        #expect(DeviceTimestamp(bcd: hex("00 00 00 00 13 00 23")) == nil)   // month 13
    }
}
