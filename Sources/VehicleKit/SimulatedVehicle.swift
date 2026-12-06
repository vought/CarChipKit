import Foundation

/// A fake CAN bus with scripted ECUs, for tests and for trying the tools without a car.
/// ECUs answer KWP requests addressed to them; everything else is ignored. Optional
/// broadcast frames appear on every receive, as a real bus's periodic traffic would.
public final class SimulatedBus: CANTransport, @unchecked Sendable {
    public struct ECU: Sendable {
        public var address: ECUAddress
        /// Request payload (service + params) → reply payload.
        public var replies: [[UInt8]: [UInt8]]
        public init(address: ECUAddress, replies: [[UInt8]: [UInt8]]) {
            self.address = address
            self.replies = replies
        }
    }

    private let lock = NSLock()
    private let queue = FrameQueue()
    private var ecus: [ECU]
    private var pendingMulti: [(ECUAddress, [UInt8])] = []
    public private(set) var sent: [CANFrame] = []
    public private(set) var listenOnly = false
    private var isOpen = false
    public var broadcast: [CANFrame]

    public init(ecus: [ECU], broadcast: [CANFrame] = []) {
        self.ecus = ecus
        self.broadcast = broadcast
    }

    public func open(bitrate: Int, listenOnly: Bool) async throws {
        lock.withLock { isOpen = true; self.listenOnly = listenOnly }
    }

    public func close() async { lock.withLock { isOpen = false } }

    public func discardPending() { queue.removeAll() }

    public func receive(timeout: Duration) async -> CANFrame? {
        if let b = lock.withLock({ broadcast.isEmpty ? nil : broadcast.randomElement() }), Bool.random() { return b }
        return await queue.next(timeout: timeout)
    }

    public func send(_ frame: CANFrame) async throws {
        let (open, lo) = lock.withLock { (isOpen, listenOnly) }
        guard open else { throw CANError.notOpen }
        guard !lo else { throw CANError.listenOnly }
        lock.withLock { sent.append(frame) }
        for ecu in ecus where ecu.address.requestID == frame.id {
            let p = ecu.address.prefix
            guard frame.data.starts(with: p) else { continue }
            let d = Array(frame.data.dropFirst(p.count))
            guard let pci = d.first else { continue }
            if pci == 0x30 {   // flow control: release queued consecutive frames
                let rest = lock.withLock { () -> [UInt8] in
                    guard let i = pendingMulti.firstIndex(where: { $0.0 == ecu.address }) else { return [] }
                    return pendingMulti.remove(at: i).1
                }
                var seq: UInt8 = 1
                var i = 0
                let per = 7 - p.count
                while i < rest.count {
                    let chunk = Array(rest[i..<min(i + per, rest.count)])
                    emit(ecu.address, p + [0x20 | (seq & 0x0f)] + chunk)
                    seq &+= 1
                    i += per
                }
                continue
            }
            guard pci >> 4 == 0 else { continue }
            let req = Array(d[1...Int(pci & 0x0f)])
            let reply = ecu.replies[req] ?? [0x7F, req[0], 0x11]   // service not supported
            if reply.count <= 7 - p.count {
                emit(ecu.address, p + [UInt8(reply.count)] + reply)
            } else {
                let firstChunk = 6 - p.count
                emit(ecu.address, p + [0x10 | UInt8(reply.count >> 8), UInt8(reply.count & 0xff)] + Array(reply.prefix(firstChunk)))
                lock.withLock { pendingMulti.append((ecu.address, Array(reply.dropFirst(firstChunk)))) }
            }
        }
    }

    private func emit(_ addr: ECUAddress, _ data: [UInt8]) {
        var d = data
        d += [UInt8](repeating: 0x00, count: max(0, 8 - d.count))
        queue.push(CANFrame(id: addr.responseID, data: d))
    }

    /// A rough stand-in for the 2008 LX570: skid control at 7B0, steering angle sensor at 7B3,
    /// a hypothetical "VGRS" at 7A1 (the real address is unknown), TPMS behind 750 as 2A.
    public static func exampleLX570() -> SimulatedBus {
        SimulatedBus(ecus: [
            ECU(address: .toyota(0x7B0), replies: [[0x1A, 0x88, 0x01]: [0x5A, 0x88, 0x01] + Array("89541-60250".utf8)]),
            ECU(address: .toyota(0x7B3), replies: [[0x1A, 0x88, 0x01]: [0x7F, 0x1A, 0x12], [0x22, 0x10, 0x04]: [0x62, 0x10, 0x04, 0x80, 0x05]]),
            ECU(address: .toyota(0x7A1), replies: [
                [0x1A, 0x88, 0x01]: [0x5A, 0x88, 0x01] + Array("VGRS-SIM".utf8),
                [0x13]: [0x53, 0x00],
                [0x21, 0x01]: [0x61, 0x01] + Array(repeating: 0x11, count: 18),   // multi-frame reply
            ]),
            ECU(address: .toyotaGateway(0x2A), replies: [[0x1A, 0x88, 0x01]: [0x5A, 0x88, 0x01, 0x54, 0x50, 0x4D, 0x53]]),
        ], broadcast: [CANFrame(id: 0x025, data: [0x00, 0x10, 0, 0, 0, 0, 0, 0x7A])])
    }
}
