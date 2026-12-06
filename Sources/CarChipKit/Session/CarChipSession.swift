import Foundation

/// Progress of a streamed download.
public struct DownloadProgress: Sendable {
    public var command: String
    public var framesReceived: Int
    public var bytesReceived: Int
    /// Best estimate of the total, from memory information when known.
    public var expectedBytes: Int?

    public var fraction: Double? {
        guard let e = expectedBytes, e > 0 else { return nil }
        return min(1, Double(bytesReceived) / Double(e))
    }
}

/// Result of a streamed command: the frames as received and their payloads joined.
public struct StreamResult: Sendable {
    public var frames: [Frame]
    public var buffer: [UInt8]
}

/// Talks to one CarChip over any `CarChipLink`. One command at a time (the device is half-duplex).
public actor CarChipSession {
    public let link: any CarChipLink
    public var replyTimeout: Duration = .seconds(2)
    public var attempts = 3

    private var decoder = FrameDecoder()
    private var isOpen = false

    public init(link: any CarChipLink) {
        self.link = link
    }

    public func open() async throws {
        guard !isOpen else { return }
        try await link.open()
        isOpen = true
    }

    public func close() async {
        guard isOpen else { return }
        await link.close()
        isOpen = false
    }

    // MARK: - Typed commands

    public func clockReading() async throws -> ClockReading {
        let payload = try await send(.serialNumberAndTime).payload
        return try decoded { try ClockReading(payload: payload) }
    }

    public func settings() async throws -> DeviceSettings {
        func byte(_ c: ReadCommand) async throws -> Int {
            let p = try await send(c).payload
            guard let b = p.first else { throw CarChipError.decoding(.tooShort(command: c.name, expected: 1, got: 0)) }
            return Int(b)
        }
        return DeviceSettings(ledEnabled: try await byte(.ledEnabled) != 0,
                              alarmEnabled: try await byte(.beepEnabled) != 0,
                              vinModeEnabled: try await byte(.vinModeEnabled) != 0,
                              carType: try await byte(.carType),
                              anomalousVehicleDetected: try await byte(.troubleByte) != 0)
    }

    public func configuration() async throws -> Configuration {
        let payload = try await send(.configuration).payload
        return try decoded { try Configuration(payload: payload) }
    }

    public func identity() async throws -> IdentityInfo {
        let payload = try await send(.identity).payload
        return try decoded { try IdentityInfo(payload: payload) }
    }

    public func memoryInformation() async throws -> MemoryInfo {
        let payload = try await send(.memoryInformation).payload
        return try decoded { try MemoryInfo(payload: payload) }
    }

    private func decoded<T>(_ body: () throws -> T) throws -> T {
        do { return try body() } catch let e as ReplyDecodingError { throw CarChipError.decoding(e) }
    }

    // MARK: - Generic

    /// Sends a single-reply read command, with retries.
    public func send(_ command: ReadCommand) async throws -> Frame {
        guard case .single(let maxLength) = command.reply else {
            preconditionFailure("\(command) is a stream command; use stream(_:)")
        }
        return try await retrying(command) {
            let frame = try await self.transact(command)
            guard frame.code == command.replyCode else {
                throw CarChipError.unexpectedReply(command: command.name, expectedCode: command.replyCode, frame: frame)
            }
            guard frame.payload.count <= maxLength else {
                throw CarChipError.replyTooLong(command: command.name, max: maxLength, got: frame.payload.count)
            }
            return frame
        }
    }

    /// Runs a streamed read command until the zero-length end frame. Restarts the whole
    /// stream on a corrupt frame (up to `attempts` times), as the device has no per-frame resend.
    public func stream(_ command: ReadCommand, expectedBytes: Int? = nil,
                       progress: (@Sendable (DownloadProgress) -> Void)? = nil) async throws -> StreamResult {
        guard case .stream = command.reply else { preconditionFailure("\(command) is not a stream command") }
        return try await retrying(command) {
            var frames: [Frame] = []
            var buffer: [UInt8] = []
            var first = try await self.transact(command)
            while true {
                try Task.checkCancellation()
                guard first.code == command.replyCode else {
                    throw CarChipError.unexpectedReply(command: command.name, expectedCode: command.replyCode, frame: first)
                }
                frames.append(first)
                if first.payload.isEmpty { break }
                buffer += first.payload
                progress?(DownloadProgress(command: command.name, framesReceived: frames.count,
                                           bytesReceived: buffer.count, expectedBytes: expectedBytes))
                first = try await self.nextFrame(for: command)
            }
            return StreamResult(frames: frames, buffer: buffer)
        }
    }

    // MARK: - Writes

    /// Sends a command that changes the device. Call only after the user has confirmed
    /// `command.effect`.
    ///
    /// Never retried automatically: if this throws a timeout, the device may or may not
    /// have applied it. Read the state back to find out.
    public func unsafeWrite(_ command: WriteCommand) async throws {
        let reply = try await exchange(command.request, name: command.name, timeout: command.timeout)
        guard reply.code == command.replyCode, reply.payload.isEmpty else {
            throw CarChipError.unexpectedReply(command: command.name, expectedCode: command.replyCode, frame: reply)
        }
    }

    // MARK: - Internals

    private func retrying<T>(_ command: ReadCommand, _ body: () async throws -> T) async throws -> T {
        var lastError: Error = CarChipError.timeout(command: command.name)
        for _ in 0..<max(1, attempts) {
            do {
                return try await body()
            } catch let e as CarChipError {
                switch e {
                case .timeout, .checksum: lastError = e      // transient: retry
                default: throw e
                }
            }
        }
        throw lastError
    }

    private func transact(_ command: ReadCommand) async throws -> Frame {
        guard !WriteCommandCodes.all.contains(command.code) || command.isMemoryRead else {
            throw CarChipError.refusedWriteCommand(code: command.code)
        }
        return try await exchange(command.request, name: command.name)
    }

    private func exchange(_ request: Frame, name: String, timeout: Duration? = nil) async throws -> Frame {
        guard isOpen else { throw CarChipError.notOpen }
        decoder.reset()
        pendingFrames.removeAll()
        link.discardPending()
        try await link.write(request.encoded)
        return try await nextFrame(name: name, timeout: timeout)
    }

    private var pendingFrames: [Result<Frame, FrameError>] = []

    private func nextFrame(for command: ReadCommand) async throws -> Frame {
        try await nextFrame(name: command.name)
    }

    private func nextFrame(name: String, timeout: Duration? = nil) async throws -> Frame {
        while pendingFrames.isEmpty {
            let chunk: [UInt8]
            do {
                chunk = try await link.receive(timeout: timeout ?? replyTimeout)
            } catch CarChipError.timeout {
                throw CarChipError.timeout(command: name)
            }
            pendingFrames += decoder.feed(chunk)
        }
        switch pendingFrames.removeFirst() {
        case .success(let f): return f
        case .failure(let e):
            pendingFrames.removeAll()
            throw CarChipError.checksum(e)
        }
    }
}
