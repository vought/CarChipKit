import Foundation

/// A diagnostic responder found on the bus.
public struct Responder: Hashable, Sendable, Codable {
    public var address: ECUAddress
    /// Raw reply to the identification request (positive or negative).
    public var reply: [UInt8]
    public var positive: Bool
}

/// Everything recorded in one session, saved as JSON next to the CarChip captures.
public struct VehicleCapture: Codable, Sendable {
    public struct LoggedFrame: Codable, Sendable {
        public var t: Double          // seconds since the capture started
        public var tx: Bool
        public var id: UInt32
        public var data: String       // hex
    }
    public struct BusID: Codable, Sendable {
        public var id: UInt32
        public var count: Int
        public var meanPeriodMs: Double?
        public var lastData: String
    }
    public struct ECURead: Codable, Sendable {
        public var address: ECUAddress
        public var identification: String?
        public var troubleCodes: String?
        /// Local identifier (hex) → reply bytes (hex), for every one that answered positively.
        public var localIdentifiers: [String: String] = [:]
        public var notes: [String] = []
    }

    public var startedAt = Date()
    public var vehicle: String?
    public var note: String?
    public var monitor: [BusID]?
    public var responders: [Responder]?
    public var reads: [ECURead]?
    public var frames: [LoggedFrame] = []

    public init() {}

    public func write(to url: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(self).write(to: url, options: .atomic)
    }
}

/// Read-only discovery on a vehicle bus. Every transmitted frame is a read-only KWP request
/// (see `KWPClient.allowedServices`); `monitor` never transmits.
public final class Discovery: @unchecked Sendable {
    public let transport: any CANTransport
    private let lock = NSLock()
    private var frames: [VehicleCapture.LoggedFrame] = []
    private let start = Date()

    /// Toyota's identification request (opendbc / openpilot firmware query): 1A 88 01 → 5A 88 01 …
    public static let identificationRequest: (service: UInt8, params: [UInt8]) = (0x1A, [0x88, 0x01])

    public init(transport: any CANTransport) { self.transport = transport }

    public var loggedFrames: [VehicleCapture.LoggedFrame] { lock.withLock { frames } }

    private func record(_ tx: Bool, _ f: CANFrame) {
        let entry = VehicleCapture.LoggedFrame(t: Date().timeIntervalSince(start), tx: tx, id: f.id,
                                               data: f.data.map { String(format: "%02X", $0) }.joined(separator: " "))
        lock.withLock { frames.append(entry) }
    }

    func client(timeout: Duration) -> KWPClient {
        var t = ISOTP(transport: transport) { [weak self] tx, f in self?.record(tx, f) }
        t.timeout = timeout
        return KWPClient(isotp: t)
    }

    /// Listens without transmitting and summarises which IDs the bus carries.
    /// The transport must have been opened listen-only.
    public func monitor(for duration: Duration) async -> [VehicleCapture.BusID] {
        var seen: [UInt32: (count: Int, first: Date, last: Date, data: [UInt8])] = [:]
        let end = ContinuousClock.now + duration
        while ContinuousClock.now < end {
            guard let f = await transport.receive(timeout: min(.milliseconds(200), end - ContinuousClock.now)) else { continue }
            record(false, f)
            let now = Date()
            if var s = seen[f.id] { s.count += 1; s.last = now; s.data = f.data; seen[f.id] = s }
            else { seen[f.id] = (1, now, now, f.data) }
        }
        return seen.keys.sorted().map { id in
            let s = seen[id]!
            let period = s.count > 1 ? s.last.timeIntervalSince(s.first) * 1000 / Double(s.count - 1) : nil
            return .init(id: id, count: s.count, meanPeriodMs: period,
                         lastData: s.data.map { String(format: "%02X", $0) }.joined(separator: " "))
        }
    }

    /// Sends the identification request to each address and keeps those that answer at all
    /// (a negative reply still proves an ECU is there).
    public func scan(_ addresses: [ECUAddress], timeout: Duration = .milliseconds(80),
                     progress: (@Sendable (Int, Int) -> Void)? = nil) async -> [Responder] {
        let kwp = client(timeout: timeout)
        var found: [Responder] = []
        for (i, addr) in addresses.enumerated() {
            progress?(i + 1, addresses.count)
            let req = Discovery.identificationRequest
            guard let reply = try? await kwp.request(req.service, req.params, to: addr) else { continue }
            switch reply {
            case .positive(let b): found.append(Responder(address: addr, reply: [req.service | 0x40] + b, positive: true))
            case .negative(let s, let c): found.append(Responder(address: addr, reply: [0x7F, s, c], positive: false))
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return found
    }

    /// 11-bit physical diagnostic IDs 700–7F7 with Toyota's +8 response, skipping the
    /// OBD functional broadcast (7DF), the 750 gateway (scanned by sub-address instead), and
    /// IDs whose response would collide with a request.
    public static var toyotaPhysicalAddresses: [ECUAddress] {
        let skip: Set<Int> = [0x7DF, 0x750]
        let ids: [Int] = (0x700...0x7F7).filter { (id: Int) -> Bool in !skip.contains(id) && (id & 0x8) == 0 }
        return ids.map { ECUAddress.toyota(UInt32($0)) }
    }

    /// Every sub-address behind Toyota's 750 gateway.
    public static var toyotaGatewayAddresses: [ECUAddress] {
        (0x00...0xFF).map { ECUAddress.toyotaGateway(UInt8($0)) }
    }

    /// Reads identification, trouble codes and every local identifier (21 01–21 FF) from one ECU.
    /// All read-only.
    public func read(_ addr: ECUAddress, localIDs: ClosedRange<UInt8> = 0x01...0xFF,
                     progress: (@Sendable (String) -> Void)? = nil) async -> VehicleCapture.ECURead {
        let kwp = client(timeout: .milliseconds(250))
        var out = VehicleCapture.ECURead(address: addr)
        func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02X", $0) }.joined(separator: " ") }

        progress?("identification")
        if case .positive(let b)? = try? await kwp.request(0x1A, [0x88, 0x01], to: addr) {
            out.identification = hex(b) + "  \"" + String(decoding: b.filter { (0x20...0x7e).contains($0) }, as: UTF8.self) + "\""
        }
        progress?("trouble codes")
        for (service, params) in [(UInt8(0x13), [UInt8]()), (0x18, [0x00, 0xFF, 0x00]), (0x17, [0xFF, 0x00])] {
            if let r = try? await kwp.request(service, params, to: addr) {
                switch r {
                case .positive(let b):
                    out.troubleCodes = String(format: "service %02X: ", service) + hex(b)
                case .negative(_, let c):
                    out.notes.append(String(format: "DTC service %02X refused: %@", service, KWPClient.negativeMeaning(c)))
                    continue
                }
                break
            }
        }
        for lid in localIDs {
            if lid % 16 == 0 { progress?(String(format: "local identifier %02X", lid)) }
            if case .positive(let b)? = try? await kwp.request(0x21, [lid], to: addr) {
                out.localIdentifiers[String(format: "%02X", lid)] = hex(b)
            }
        }
        return out
    }
}
