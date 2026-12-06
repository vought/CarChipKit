import Foundation

/// How a diagnostic request reaches one ECU over CAN (ISO 15765-2 / ISO-TP).
public enum ECUAddress: Hashable, Sendable, Codable, CustomStringConvertible {
    /// 11-bit physical addressing: request on `request`, reply on `response`
    /// (Toyota: response = request + 8, e.g. skid control 7B0 → 7B8).
    case normal(request: UInt32, response: UInt32)
    /// Toyota's shared gateway scheme: request on 750 with the target module's
    /// sub-address as the first data byte; reply on 758 with that byte first.
    case extended(request: UInt32, response: UInt32, target: UInt8)

    public static func toyota(_ request: UInt32) -> ECUAddress { .normal(request: request, response: request + 8) }
    public static func toyotaGateway(_ sub: UInt8) -> ECUAddress { .extended(request: 0x750, response: 0x758, target: sub) }

    var requestID: UInt32 { switch self { case .normal(let r, _), .extended(let r, _, _): r } }
    var responseID: UInt32 { switch self { case .normal(_, let r), .extended(_, let r, _): r } }
    var prefix: [UInt8] { if case .extended(_, _, let t) = self { [t] } else { [] } }

    public var description: String {
        switch self {
        case .normal(let q, let r): String(format: "%03X→%03X", q, r)
        case .extended(let q, let r, let t): String(format: "%03X[%02X]→%03X", q, t, r)
        }
    }
}

public enum ISOTPError: Error, Equatable, Sendable {
    case requestTooLong
    case timeout
    case unexpectedFrame(String)
}

/// Minimal ISO-TP: single-frame requests (all read-only diagnostic requests fit), and
/// single- or multi-frame responses with flow control.
public struct ISOTP: Sendable {
    public let transport: any CANTransport
    public var timeout: Duration = .milliseconds(150)
    /// Frames sent and received, for capture files.
    public typealias Logger = @Sendable (_ outgoing: Bool, _ frame: CANFrame) -> Void
    public var log: Logger?

    public init(transport: any CANTransport, log: Logger? = nil) {
        self.transport = transport
        self.log = log
    }

    /// Sends one request and returns the reassembled response payload.
    public func exchange(_ payload: [UInt8], with ecu: ECUAddress, pending: Duration = .seconds(2)) async throws -> [UInt8] {
        let prefix = ecu.prefix
        let maxSingle = 7 - prefix.count
        guard payload.count <= maxSingle, !payload.isEmpty else { throw ISOTPError.requestTooLong }
        transport.discardPending()
        var data = prefix + [UInt8(payload.count)] + payload
        data += [UInt8](repeating: 0x00, count: 8 - data.count)
        let frame = CANFrame(id: ecu.requestID, data: data)
        log?(true, frame)
        try await transport.send(frame)
        return try await receive(from: ecu)
    }

    func receive(from ecu: ECUAddress) async throws -> [UInt8] {
        let p = ecu.prefix.count
        var expected = 0
        var buffer: [UInt8] = []
        var nextSeq: UInt8 = 1
        while true {
            guard let f = await nextFrame(from: ecu) else { throw ISOTPError.timeout }
            let d = Array(f.data.dropFirst(p))
            guard let pci = d.first else { continue }
            switch pci >> 4 {
            case 0x0:   // single frame
                let n = Int(pci & 0x0f)
                guard n > 0, d.count >= 1 + n else { throw ISOTPError.unexpectedFrame(f.description) }
                return Array(d[1...n])
            case 0x1:   // first frame: send flow control "continue, no block limit, no gap"
                guard d.count >= 2 else { throw ISOTPError.unexpectedFrame(f.description) }
                expected = Int(pci & 0x0f) << 8 | Int(d[1])
                buffer = Array(d.dropFirst(2))
                var fc = ecu.prefix + [0x30, 0x00, 0x00]
                fc += [UInt8](repeating: 0x00, count: 8 - fc.count)
                let flow = CANFrame(id: ecu.requestID, data: fc)
                log?(true, flow)
                try await transport.send(flow)
            case 0x2:   // consecutive frame
                guard expected > 0, pci & 0x0f == nextSeq & 0x0f else { throw ISOTPError.unexpectedFrame(f.description) }
                nextSeq &+= 1
                buffer += d.dropFirst()
                if buffer.count >= expected { return Array(buffer.prefix(expected)) }
            default:
                continue
            }
        }
    }

    private func nextFrame(from ecu: ECUAddress) async -> CANFrame? {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            guard let f = await transport.receive(timeout: deadline - ContinuousClock.now) else { return nil }
            log?(false, f)
            guard f.id == ecu.responseID else { continue }
            if case .extended(_, _, let t) = ecu, f.data.first != t { continue }
            return f
        }
        return nil
    }
}
