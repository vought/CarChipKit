import Foundation

/// One classic CAN frame (up to 8 data bytes).
public struct CANFrame: Hashable, Sendable, Codable, CustomStringConvertible {
    public var id: UInt32
    public var extended: Bool
    public var data: [UInt8]

    public init(id: UInt32, extended: Bool = false, data: [UInt8]) {
        precondition(data.count <= 8, "classic CAN carries at most 8 bytes")
        self.id = id
        self.extended = extended
        self.data = data
    }

    public var description: String {
        (extended ? String(format: "%08X", id) : String(format: "%03X", id)) + "  " +
            data.map { String(format: "%02X", $0) }.joined(separator: " ")
    }
}

public enum CANError: Error, Equatable, Sendable, CustomStringConvertible {
    case notOpen
    /// The interface was opened listen-only; it cannot transmit.
    case listenOnly
    case portUnavailable(String)
    case interfaceError(String)

    public var description: String {
        switch self {
        case .notOpen: return "The CAN interface isn't open."
        case .listenOnly: return "The CAN interface is in listen-only mode and won't transmit."
        case .portUnavailable(let s): return "Couldn't open the CAN interface: \(s)"
        case .interfaceError(let s): return "CAN interface error: \(s)"
        }
    }
}

/// A CAN interface: SLCAN over serial (e.g. CANable), or a replay.
public protocol CANTransport: AnyObject, Sendable {
    /// Opens the bus. `listenOnly` must make the interface physically unable to transmit
    /// (or acknowledge) frames where the hardware supports it; `send` must then throw.
    func open(bitrate: Int, listenOnly: Bool) async throws
    func close() async
    func send(_ frame: CANFrame) async throws
    /// Next received frame, or nil if none arrives in time.
    func receive(timeout: Duration) async -> CANFrame?
    /// Drops frames received so far.
    func discardPending()
}

/// Thread-safe queue of received frames with a timed async wait (shared by transports).
public final class FrameQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [CANFrame] = []
    private var waiter: (id: UInt64, cont: CheckedContinuation<CANFrame?, Never>)?
    private var nextID: UInt64 = 0

    public init() {}

    public func push(_ f: CANFrame) {
        lock.lock()
        if let w = waiter {
            waiter = nil
            lock.unlock()
            w.cont.resume(returning: f)
        } else {
            items.append(f)
            lock.unlock()
        }
    }

    public func removeAll() { lock.withLock { items.removeAll() } }

    public func next(timeout: Duration) async -> CANFrame? {
        if let f = lock.withLock({ items.isEmpty ? nil : items.removeFirst() }) { return f }
        return await withCheckedContinuation { (cont: CheckedContinuation<CANFrame?, Never>) in
            lock.lock()
            if !items.isEmpty {
                let f = items.removeFirst()
                lock.unlock()
                cont.resume(returning: f)
                return
            }
            nextID += 1
            let id = nextID
            waiter = (id, cont)
            lock.unlock()
            Task {
                try? await Task.sleep(for: timeout)
                self.expire(id)
            }
        }
    }

    private func expire(_ id: UInt64) {
        lock.lock()
        guard let w = waiter, w.id == id else { lock.unlock(); return }
        waiter = nil
        lock.unlock()
        w.cont.resume(returning: nil)
    }
}
