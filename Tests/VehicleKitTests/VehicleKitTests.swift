import Testing
@testable import VehicleKit

@Suite struct VehicleKitTests {
    func client(_ bus: SimulatedBus) -> KWPClient { KWPClient(isotp: ISOTP(transport: bus)) }

    @Test func writeServicesAreRefusedBeforeTransmitting() async throws {
        let bus = SimulatedBus.exampleLX570()
        try await bus.open(bitrate: 500_000, listenOnly: false)
        for service: UInt8 in [0x10, 0x11, 0x14, 0x27, 0x2E, 0x2F, 0x30, 0x31, 0x34, 0x3B] {
            await #expect(throws: KWPClient.KWPError.refused(service: service)) {
                _ = try await client(bus).request(service, [0x01], to: .toyota(0x7A1))
            }
        }
        #expect(bus.sent.isEmpty)
    }

    @Test func listenOnlyNeverTransmits() async throws {
        let bus = SimulatedBus.exampleLX570()
        try await bus.open(bitrate: 500_000, listenOnly: true)
        await #expect(throws: CANError.listenOnly) {
            _ = try await client(bus).request(0x1A, [0x88, 0x01], to: .toyota(0x7B0))
        }
        #expect(bus.sent.isEmpty)
    }

    @Test func singleFrameRequestLayout() async throws {
        let bus = SimulatedBus.exampleLX570()
        try await bus.open(bitrate: 500_000, listenOnly: false)
        _ = try await client(bus).request(0x1A, [0x88, 0x01], to: .toyota(0x7B0))
        #expect(bus.sent.first == CANFrame(id: 0x7B0, data: [0x03, 0x1A, 0x88, 0x01, 0, 0, 0, 0]))
        _ = try await client(bus).request(0x1A, [0x88, 0x01], to: .toyotaGateway(0x2A))
        // The 7-byte reply needs two frames behind the gateway, so a flow-control frame follows the request.
        #expect(bus.sent.contains(CANFrame(id: 0x750, data: [0x2A, 0x03, 0x1A, 0x88, 0x01, 0, 0, 0])))
        #expect(bus.sent.last == CANFrame(id: 0x750, data: [0x2A, 0x30, 0x00, 0x00, 0, 0, 0, 0]))
    }

    @Test func multiFrameReplyIsReassembledWithFlowControl() async throws {
        let bus = SimulatedBus.exampleLX570()
        try await bus.open(bitrate: 500_000, listenOnly: false)
        let r = try await client(bus).request(0x21, [0x01], to: .toyota(0x7A1))
        #expect(r == .positive([0x01] + Array(repeating: 0x11, count: 18)))
        #expect(bus.sent.contains { $0.id == 0x7A1 && $0.data.first == 0x30 })   // flow control sent
    }

    @Test func negativeRepliesAreReported() async throws {
        let bus = SimulatedBus.exampleLX570()
        try await bus.open(bitrate: 500_000, listenOnly: false)
        let r = try await client(bus).request(0x1A, [0x88, 0x01], to: .toyota(0x7B3))
        #expect(r == .negative(service: 0x1A, code: 0x12))
    }

    @Test func scanFindsEveryECUIncludingGatewayModules() async throws {
        let bus = SimulatedBus.exampleLX570()
        try await bus.open(bitrate: 500_000, listenOnly: false)
        let d = Discovery(transport: bus)
        let found = await d.scan(Discovery.toyotaPhysicalAddresses + Discovery.toyotaGatewayAddresses, timeout: .milliseconds(15))
        #expect(Set(found.map(\.address)) == [.toyota(0x7A1), .toyota(0x7B0), .toyota(0x7B3), .toyotaGateway(0x2A)])
        #expect(found.first { $0.address == .toyota(0x7B3) }?.positive == false)
        // Every frame sent is either the identification request or ISO-TP flow control.
        for f in bus.sent {
            let pci = f.id == 0x750 ? f.data[1] : f.data[0]
            if pci == 0x30 { continue }
            #expect(Array(f.data.dropFirst(f.id == 0x750 ? 2 : 1).prefix(3)) == [0x1A, 0x88, 0x01])
        }
    }

    @Test func physicalAddressListSkipsBroadcastAndResponseIDs() {
        let ids = Discovery.toyotaPhysicalAddresses.compactMap { a -> UInt32? in if case .normal(let q, _) = a { q } else { nil } }
        #expect(!ids.contains(0x7DF))
        #expect(!ids.contains(0x750))   // the gateway is scanned by sub-address
        #expect(!ids.contains(0x7B8))
        #expect(ids.contains(0x7B0) && ids.contains(0x7A1) && ids.contains(0x7B3))
    }

    @Test func readCollectsIdentificationCodesAndLocalIDs() async throws {
        let bus = SimulatedBus.exampleLX570()
        try await bus.open(bitrate: 500_000, listenOnly: false)
        let r = await Discovery(transport: bus).read(.toyota(0x7A1), localIDs: 0x01...0x04)
        #expect(r.identification?.contains("VGRS-SIM") == true)
        #expect(r.troubleCodes == "service 13: 00")
        #expect(r.localIdentifiers.keys.sorted() == ["01"])
    }
}
