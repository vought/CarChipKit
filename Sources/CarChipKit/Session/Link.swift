import Foundation

public enum CarChipError: Error, Equatable, Sendable, CustomStringConvertible {
    case deviceNotFound
    /// Another process (e.g. UTM) holds the device exclusively.
    case deviceInUse(owner: String)
    case openFailed(String)
    case ioFailed(String)
    case notOpen
    case timeout(command: String)
    case unexpectedReply(command: String, expectedCode: UInt8, frame: Frame)
    case replyTooLong(command: String, max: Int, got: Int)
    case checksum(FrameError)
    case refusedWriteCommand(code: UInt8)
    case decoding(ReplyDecodingError)

    public var description: String {
        switch self {
        case .deviceNotFound: return "No CarChip found. Is it plugged in?"
        case .deviceInUse(let owner): return "The CarChip is in use by \(owner). Disconnect it there first (e.g. UTM's USB menu)."
        case .openFailed(let s): return "Couldn't open the CarChip: \(s)"
        case .ioFailed(let s): return "USB communication failed: \(s)"
        case .notOpen: return "The connection isn't open."
        case .timeout(let c): return "No reply from the CarChip (\(c))."
        case .unexpectedReply(let c, let e, let f):
            return String(format: "Unexpected reply to %@: code %02x (expected %02x), %d bytes", c, f.code, e, f.payload.count)
        case .replyTooLong(let c, let m, let g): return "Reply to \(c) too long: \(g) bytes (max \(m))."
        case .checksum(let e): return "Corrupt reply: \(e)"
        case .refusedWriteCommand(let code): return String(format: "Refused to send command %02x: it changes the device.", code)
        case .decoding(let e): return "Couldn't decode reply: \(e)"
        }
    }
}

/// A byte pipe to a CarChip. Implemented by the HID bridge and by
/// `ReplayLink` for tests. Links handle their own transport setup (e.g. baud rate).
public protocol CarChipLink: AnyObject, Sendable {
    func open() async throws
    func close() async
    /// Sends serial bytes to the CarChip.
    func write(_ bytes: [UInt8]) async throws
    /// Next chunk of received bytes (one HID report, or one serial read).
    /// Throws `CarChipError.timeout` if nothing arrives in time.
    func receive(timeout: Duration) async throws -> [UInt8]
    /// Drops anything already received but not yet read.
    func discardPending()
}

/// Thread-safe queue of received chunks with a timed async wait.
/// Links push from their I/O callbacks and pull from `receive(timeout:)`.
public final class ReceiveQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var chunks: [[UInt8]] = []
    private var waiter: (id: UInt64, continuation: CheckedContinuation<[UInt8]?, Never>)?
    private var nextID: UInt64 = 0

    public init() {}

    public func push(_ chunk: [UInt8]) {
        lock.lock()
        if let w = waiter {
            waiter = nil
            lock.unlock()
            w.continuation.resume(returning: chunk)
        } else {
            chunks.append(chunk)
            lock.unlock()
        }
    }

    public func removeAll() {
        lock.lock(); chunks.removeAll(); lock.unlock()
    }

    /// Returns the next chunk, or nil on timeout.
    public func next(timeout: Duration) async -> [UInt8]? {
        if let c = lock.withLock({ chunks.isEmpty ? nil : chunks.removeFirst() }) { return c }
        return await withCheckedContinuation { (cont: CheckedContinuation<[UInt8]?, Never>) in
            lock.lock()
            if !chunks.isEmpty {
                let c = chunks.removeFirst()
                lock.unlock()
                cont.resume(returning: c)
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
        w.continuation.resume(returning: nil)
    }
}
