import Foundation

/// A fake CarChip for tests and offline development: answers each request with
/// pre-recorded chunks (e.g. HID reports copied from `Captures/`).
public final class ReplayLink: CarChipLink, @unchecked Sendable {
    private let lock = NSLock()
    private var script: [[UInt8]: [[UInt8]]]
    private let queue = ReceiveQueue()
    public private(set) var written: [[UInt8]] = []
    public private(set) var isOpen = false

    /// - Parameter script: request bytes (an encoded frame) → reply chunks to deliver.
    public init(script: [[UInt8]: [[UInt8]]]) {
        self.script = script
    }

    public func open() async throws { isOpen = true }
    public func close() async { isOpen = false }

    public func write(_ bytes: [UInt8]) async throws {
        guard isOpen else { throw CarChipError.notOpen }
        let replies = lock.withLock {
            written.append(bytes)
            return script[bytes] ?? []
        }
        for r in replies { queue.push(r) }
    }

    public func receive(timeout: Duration) async throws -> [UInt8] {
        guard let chunk = await queue.next(timeout: timeout) else { throw CarChipError.timeout(command: "receive") }
        return chunk
    }

    public func discardPending() { queue.removeAll() }
}
