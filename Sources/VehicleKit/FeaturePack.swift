import Foundation

/// A manufacturer feature pack: which ECUs a make has, what can be read from them and how to
/// decode it, and (gated) service functions. Packs are JSON data (Packs/*.json).
///
/// Safety is part of the format: `validate()` rejects any read-tier request that isn't a
/// read-only service, and service actions stay disabled unless they come from a verified capture.
public struct FeaturePack: Codable, Sendable {
    public static let formatVersion = 1

    public var format: Int
    public var id: String
    public var name: String
    public var version: String
    /// Vehicles the pack is meant for (free text plus optional VIN prefixes).
    public var vehicles: [VehicleMatch]
    public var ecus: [ECU]
    public var actions: [Action]?

    public struct VehicleMatch: Codable, Sendable {
        public var description: String
        /// World manufacturer identifier + vehicle descriptor prefixes, e.g. "JTJHY00W".
        public var vinPrefixes: [String]?
    }

    public struct ECU: Codable, Sendable {
        public var id: String
        public var name: String
        public var address: Address
        /// verified = seen answering on a real vehicle (with source); candidate = inferred, to be confirmed.
        public var status: Status
        public var source: String?
        public var notes: String?
        public var parameters: [Parameter]?
    }

    public enum Status: String, Codable, Sendable { case verified, candidate }

    public struct Address: Codable, Sendable {
        /// Request CAN ID (hex string, e.g. "7B0"); "7DF" means OBD-II functional broadcast.
        public var request: String
        /// Response CAN ID; nil = request + 8 (Toyota and most ISO 15765 ECUs).
        public var response: String?
        /// Extended-address byte for gateway schemes (Toyota 750 + sub-address).
        public var subAddress: String?

        public var ecuAddress: ECUAddress? {
            guard let q = UInt32(request, radix: 16) else { return nil }
            let r = response.flatMap { UInt32($0, radix: 16) } ?? q + 8
            if let sub = subAddress.flatMap({ UInt8($0, radix: 16) }) { return .extended(request: q, response: r, target: sub) }
            return .normal(request: q, response: r)
        }
    }

    public struct Parameter: Codable, Sendable {
        public var id: String
        public var name: String
        public var tier: Tier
        /// Request bytes as hex, e.g. "01 0C" (OBD mode 01 PID 0C) or "21 01" (Toyota local ID 01).
        public var request: String
        /// Which bytes of the positive response (after the echoed service and identifier) to decode.
        public var decode: Decode
        public var status: Status
        public var source: String?

        public var requestBytes: [UInt8] { FeaturePack.hex(request) }
    }

    /// A structured decode rule (no formula strings to evaluate).
    public struct Decode: Codable, Sendable {
        /// Index of the first data byte after the response header.
        public var offset: Int
        /// 1, 2 or 4 bytes.
        public var length: Int
        public var endian: Endian?
        public var signed: Bool?
        public var scale: Double?
        public var add: Double?
        public var unit: String
        /// For enumerations: raw value (decimal string) → label.
        public var labels: [String: String]?

        public enum Endian: String, Codable, Sendable { case big, little }

        /// value = raw × scale + add.
        public func value(from data: [UInt8]) -> Double? {
            guard offset >= 0, length > 0, data.count >= offset + length else { return nil }
            var bytes = Array(data[offset..<offset + length])
            if endian == .little { bytes.reverse() }
            var raw: Int64 = 0
            for b in bytes { raw = raw << 8 | Int64(b) }
            if signed == true, let top = bytes.first, top & 0x80 != 0 { raw -= Int64(1) << (8 * length) }
            return Double(raw) * (scale ?? 1) + (add ?? 0)
        }
    }

    public enum Tier: String, Codable, Sendable, Comparable {
        /// Legislated OBD-II (modes 01–0A to 7DF/7E0–7E7).
        case obd
        /// Manufacturer read-only data and codes.
        case read
        /// Gated service functions (calibrations, resets, coding).
        case service

        public static func < (a: Tier, b: Tier) -> Bool {
            let order: [Tier] = [.obd, .read, .service]
            return order.firstIndex(of: a)! < order.firstIndex(of: b)!
        }
    }

    /// A service function. Disabled unless `verified` and built from an understood capture.
    public struct Action: Codable, Sendable {
        public var id: String
        public var name: String
        public var ecu: String
        public var tier: Tier
        public var verified: Bool
        public var source: String?
        /// Conditions the app must confirm first (e.g. "vehicle stationary", "engine running").
        public var preconditions: [String]
        /// Exact request sequence, hex. Empty until captured.
        public var steps: [String]
        public var warning: String
        public var notes: String?
    }

    public enum ValidationError: Error, Equatable, Sendable, CustomStringConvertible {
        case unsupportedFormat(Int)
        case badAddress(ecu: String)
        case unknownECU(action: String, ecu: String)
        case notReadOnly(parameter: String, service: String)
        case wrongTier(parameter: String)
        case unverifiedActionWithSteps(action: String)
        case badDecode(parameter: String)

        public var description: String {
            switch self {
            case .unsupportedFormat(let v): "Pack format \(v) isn't supported (expected \(FeaturePack.formatVersion))."
            case .badAddress(let e): "ECU \(e) has an invalid address."
            case .unknownECU(let a, let e): "Action \(a) refers to unknown ECU \(e)."
            case .notReadOnly(let p, let s): "Parameter \(p) uses service \(s), which is not read-only."
            case .wrongTier(let p): "Parameter \(p) is in the service tier; parameters must be obd or read."
            case .unverifiedActionWithSteps(let a): "Action \(a) has request steps but isn't verified."
            case .badDecode(let p): "Parameter \(p) has an invalid decode rule."
            }
        }
    }

    /// OBD-II modes allowed at the obd tier (read-only: current data, freeze frame, stored/pending/permanent DTCs, O2, tests, vehicle info).
    /// Mode 04 (clear DTCs) and 08 (control) are excluded.
    static let obdReadModes: Set<UInt8> = [0x01, 0x02, 0x03, 0x05, 0x06, 0x07, 0x09, 0x0A]

    /// Checks the pack against the format and safety rules. Call before using a pack.
    public func validate() throws {
        guard format == FeaturePack.formatVersion else { throw ValidationError.unsupportedFormat(format) }
        let ecuIDs = Set(ecus.map(\.id))
        for e in ecus {
            guard e.address.ecuAddress != nil else { throw ValidationError.badAddress(ecu: e.id) }
            for p in e.parameters ?? [] {
                guard p.tier != .service else { throw ValidationError.wrongTier(parameter: p.id) }
                guard let service = p.requestBytes.first, (1...2).contains(p.decode.length) || p.decode.length == 4,
                      p.decode.offset >= 0 else { throw ValidationError.badDecode(parameter: p.id) }
                let ok = p.tier == .obd ? FeaturePack.obdReadModes.contains(service)
                                        : KWPClient.allowedServices[service] != nil
                guard ok else { throw ValidationError.notReadOnly(parameter: p.id, service: String(format: "%02X", service)) }
            }
        }
        for a in actions ?? [] {
            guard ecuIDs.contains(a.ecu) else { throw ValidationError.unknownECU(action: a.id, ecu: a.ecu) }
            if !a.verified && !a.steps.isEmpty { throw ValidationError.unverifiedActionWithSteps(action: a.id) }
        }
    }

    public static func load(from url: URL) throws -> FeaturePack {
        let pack = try JSONDecoder().decode(FeaturePack.self, from: Data(contentsOf: url))
        try pack.validate()
        return pack
    }

    static func hex(_ s: String) -> [UInt8] {
        s.split(whereSeparator: { $0 == " " }).compactMap { UInt8($0, radix: 16) }
    }
}
