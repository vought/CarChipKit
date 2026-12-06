/// One CarChip protocol frame: `55 <code> <length> <payload…> <crc>`.
/// See Docs/PROTOCOL.md §3.
public struct Frame: Equatable, Hashable, Sendable {
    public static let sync: UInt8 = 0x55
    /// Largest payload a length byte can describe.
    public static let maxPayload = 255

    public var code: UInt8
    public var payload: [UInt8]

    public init(code: UInt8, payload: [UInt8] = []) {
        precondition(payload.count <= Frame.maxPayload, "payload too long")
        self.code = code
        self.payload = payload
    }

    /// Wire bytes including sync and CRC.
    public var encoded: [UInt8] {
        var bytes: [UInt8] = [Frame.sync, code, UInt8(payload.count)] + payload
        bytes.append(CRC8.j1850(bytes))
        return bytes
    }
}

public enum FrameError: Error, Equatable, Sendable {
    case badChecksum(expected: UInt8, received: UInt8, frameCode: UInt8)
}

/// Incremental decoder: feed it bytes in any chunking (USB reports, serial reads)
/// and it returns complete frames.
///
/// Between frames it skips anything that isn't the sync byte. That covers the zero
/// padding at the end of each HID report and lets it resynchronise after noise.
public struct FrameDecoder: Sendable {
    private enum State: Sendable {
        case seekingSync
        case code
        case length(code: UInt8)
        case payload(code: UInt8, length: Int, bytes: [UInt8])
        case checksum(code: UInt8, bytes: [UInt8])
    }

    private var state: State = .seekingSync
    /// Bytes skipped while looking for a sync byte (padding, noise). For diagnostics.
    public private(set) var skippedBytes = 0

    public init() {}

    /// Feeds bytes in. Returns frames completed by these bytes, in order.
    /// A frame with a bad checksum is returned as `.failure` and decoding continues.
    public mutating func feed<C: Collection>(_ bytes: C) -> [Result<Frame, FrameError>] where C.Element == UInt8 {
        var out: [Result<Frame, FrameError>] = []
        for byte in bytes {
            switch state {
            case .seekingSync:
                if byte == Frame.sync { state = .code } else { skippedBytes += 1 }
            case .code:
                state = .length(code: byte)
            case .length(let code):
                state = byte == 0 ? .checksum(code: code, bytes: []) : .payload(code: code, length: Int(byte), bytes: [])
            case .payload(let code, let length, var payload):
                payload.append(byte)
                state = payload.count == length ? .checksum(code: code, bytes: payload) : .payload(code: code, length: length, bytes: payload)
            case .checksum(let code, let payload):
                let expected = CRC8.j1850([Frame.sync, code, UInt8(payload.count)] + payload)
                out.append(expected == byte
                    ? .success(Frame(code: code, payload: payload))
                    : .failure(.badChecksum(expected: expected, received: byte, frameCode: code)))
                state = .seekingSync
            }
        }
        return out
    }

    /// Drops any partial frame, for example after a timeout.
    public mutating func reset() { state = .seekingSync }

    public var isIdle: Bool { if case .seekingSync = state { return true } else { return false } }
}
