import Foundation
import Testing
@testable import VehicleKit

@Suite struct FeaturePackTests {
    static let packsDir = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Packs")

    @Test func seedPacksLoadAndValidate() throws {
        let obd = try FeaturePack.load(from: Self.packsDir.appendingPathComponent("obd2-standard.json"))
        let toyota = try FeaturePack.load(from: Self.packsDir.appendingPathComponent("toyota-lexus.json"))
        #expect(obd.ecus.first?.parameters?.count == 12)
        #expect(toyota.ecus.contains { $0.id == "tpms" && $0.address.ecuAddress == .toyotaGateway(0x2A) })
        #expect(toyota.ecus.first { $0.id == "skid-control" }?.address.ecuAddress == .toyota(0x7B0))
        // Only addresses from published sources; nothing unconfirmed and no service actions.
        #expect(toyota.ecus.allSatisfy { $0.status == .verified })
        #expect(toyota.actions == nil)
    }

    @Test func decodeRulesMatchTheStandard() throws {
        let obd = try FeaturePack.load(from: Self.packsDir.appendingPathComponent("obd2-standard.json"))
        let params = Dictionary(uniqueKeysWithValues: obd.ecus[0].parameters!.map { ($0.id, $0) })
        #expect(params["rpm"]!.decode.value(from: [0x1A, 0xF8]) == 1726)     // (0x1AF8)/4
        #expect(params["coolant"]!.decode.value(from: [0x7B]) == 83)          // 123 − 40
        #expect(params["timing"]!.decode.value(from: [0x90]) == 8)            // 144/2 − 64
        #expect(params["module-voltage"]!.decode.value(from: [0x36, 0xB0]) == 14)
    }

    @Test func signedAndLittleEndianDecoding() {
        let d = FeaturePack.Decode(offset: 1, length: 2, endian: .little, signed: true, scale: 0.1, add: nil, unit: "°", labels: nil)
        #expect(d.value(from: [0x00, 0x9C, 0xFF]) == -10)                    // 0xFF9C = −100 × 0.1
        #expect(d.value(from: [0x00]) == nil)                                 // too short
    }

    func pack(parameterRequest: String, tier: FeaturePack.Tier, action: FeaturePack.Action? = nil) -> FeaturePack {
        FeaturePack(format: 1, id: "t", name: "t", version: "0", vehicles: [],
                    ecus: [.init(id: "e", name: "e", address: .init(request: "7B0"), status: .candidate,
                                 parameters: [.init(id: "p", name: "p", tier: tier, request: parameterRequest,
                                                    decode: .init(offset: 0, length: 1, unit: ""), status: .candidate)])],
                    actions: action.map { [$0] })
    }

    @Test func writeServicesAreRejectedInPacks() {
        for req in ["14 FF 00", "31 01", "2F 01 03", "3B 01 00", "27 01", "10 03", "11 01"] {
            #expect(throws: FeaturePack.ValidationError.self) { try pack(parameterRequest: req, tier: .read).validate() }
        }
        #expect(throws: FeaturePack.ValidationError.self) { try pack(parameterRequest: "04", tier: .obd).validate() }   // clear DTCs
        #expect(throws: FeaturePack.ValidationError.self) { try pack(parameterRequest: "21 01", tier: .service).validate() }
        #expect(throws: Never.self) { try pack(parameterRequest: "21 01", tier: .read).validate() }
    }

    @Test func unverifiedActionsCannotCarrySteps() {
        let a = FeaturePack.Action(id: "x", name: "x", ecu: "e", tier: .service, verified: false, source: nil,
                                   preconditions: [], steps: ["31 01 00 01"], warning: "", notes: nil)
        #expect(throws: FeaturePack.ValidationError.unverifiedActionWithSteps(action: "x")) {
            try pack(parameterRequest: "21 01", tier: .read, action: a).validate()
        }
    }
}
