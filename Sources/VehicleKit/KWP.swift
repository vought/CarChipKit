import Foundation

/// KWP2000-on-CAN client restricted to read-only services.
///
/// Toyota chassis ECUs of the 2008 era speak KWP2000 over ISO-TP. This client can only send the
/// services in `allowedServices`. Anything that changes an ECU — clearing codes (14),
/// sessions (10), security access (27), I/O control (2F/30), routines (31), writes (2E/3B),
/// resets (11), downloads (34–37) — is refused before anything is transmitted.
public struct KWPClient: Sendable {
    public static let allowedServices: [UInt8: String] = [
        0x1A: "read ECU identification",
        0x21: "read data by local identifier",
        0x22: "read data by common identifier",
        0x13: "read diagnostic trouble codes",
        0x17: "read status of trouble codes",
        0x18: "read trouble codes by status",
        0x3E: "tester present",
    ]

    public enum Reply: Equatable, Sendable {
        case positive([UInt8])                       // bytes after the response service ID
        case negative(service: UInt8, code: UInt8)   // 7F <service> <code>
    }

    public enum KWPError: Error, Equatable, Sendable, CustomStringConvertible {
        case refused(service: UInt8)
        case malformed([UInt8])
        public var description: String {
            switch self {
            case .refused(let s): return String(format: "Service %02X is not read-only; refused.", s)
            case .malformed(let b): return "Malformed reply: " + b.map { String(format: "%02X", $0) }.joined(separator: " ")
            }
        }
    }

    public let isotp: ISOTP

    public init(isotp: ISOTP) { self.isotp = isotp }

    public func request(_ service: UInt8, _ params: [UInt8] = [], to ecu: ECUAddress) async throws -> Reply {
        guard KWPClient.allowedServices[service] != nil else { throw KWPError.refused(service: service) }
        var reply = try await isotp.exchange([service] + params, with: ecu)
        // 7F xx 78 = "response pending": the ECU will answer again.
        var waits = 0
        while reply.count >= 3, reply[0] == 0x7F, reply[2] == 0x78, waits < 10 {
            waits += 1
            reply = try await isotp.receive(from: ecu)
        }
        if reply.first == service | 0x40 { return .positive(Array(reply.dropFirst())) }
        if reply.count >= 3, reply[0] == 0x7F, reply[1] == service { return .negative(service: service, code: reply[2]) }
        throw KWPError.malformed(reply)
    }

    public static func negativeMeaning(_ code: UInt8) -> String {
        switch code {
        case 0x10: "general reject"
        case 0x11: "service not supported"
        case 0x12: "sub-function not supported / invalid format"
        case 0x22: "conditions not correct"
        case 0x31: "request out of range"
        case 0x33: "security access denied"
        case 0x78: "response pending"
        case 0x80: "service not supported in active session"
        default: String(format: "code %02X", code)
        }
    }
}
