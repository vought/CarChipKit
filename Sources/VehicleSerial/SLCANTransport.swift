#if os(macOS)
import Foundation
import Darwin
import VehicleKit

/// CAN over a serial port using the SLCAN (Lawicel) text protocol: CANable and many USB-CAN
/// adapters. Opening listen-only sends `L`,
/// which puts the adapter in silent mode (no transmit, no ACK); `send` then refuses.
public final class SLCANTransport: CANTransport, @unchecked Sendable {
    public let path: String
    public let serialBaud: speed_t
    private var fd: Int32 = -1
    private let queue = FrameQueue()
    private let lock = NSLock()
    private var listenOnly = true
    private var reader: Thread?
    private var running = false
    private var line: [UInt8] = []

    public init(path: String, serialBaud: speed_t = 115_200) {
        self.path = path
        self.serialBaud = serialBaud
    }

    /// Serial ports that could be a CAN adapter.
    public static func candidatePorts() -> [String] {
        let all = (try? FileManager.default.contentsOfDirectory(atPath: "/dev")) ?? []
        return all.filter { $0.hasPrefix("cu.usbserial") || $0.hasPrefix("cu.usbmodem") || $0.hasPrefix("cu.wchusbserial") || $0.hasPrefix("cu.SLAB") }
            .sorted().map { "/dev/" + $0 }
    }

    public func open(bitrate: Int, listenOnly: Bool) async throws {
        let code: String
        switch bitrate {
        case 125_000: code = "S4"
        case 250_000: code = "S5"
        case 500_000: code = "S6"
        case 1_000_000: code = "S8"
        default: throw CANError.portUnavailable("unsupported bitrate \(bitrate)")
        }
        fd = Darwin.open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard fd >= 0 else { throw CANError.portUnavailable("\(path): \(String(cString: strerror(errno)))") }
        var t = termios()
        tcgetattr(fd, &t)
        cfmakeraw(&t)
        cfsetspeed(&t, serialBaud)
        t.c_cflag |= tcflag_t(CLOCAL | CREAD)
        tcsetattr(fd, TCSANOW, &t)
        _ = fcntl(fd, F_SETFL, 0)   // blocking reads on the reader thread

        lock.withLock { self.listenOnly = listenOnly; running = true }
        let thread = Thread { [weak self] in self?.readLoop() }
        thread.name = "SLCAN reader"
        thread.start()
        reader = thread

        writeLine("C")                       // close if it was open
        try await Task.sleep(for: .milliseconds(50))
        writeLine(code)
        writeLine(listenOnly ? "L" : "O")    // L = listen-only (silent), O = normal
        try await Task.sleep(for: .milliseconds(100))
        queue.removeAll()
    }

    public func close() async {
        guard fd >= 0 else { return }
        writeLine("C")
        lock.withLock { running = false }
        Darwin.close(fd)
        fd = -1
    }

    public func send(_ frame: CANFrame) async throws {
        guard fd >= 0 else { throw CANError.notOpen }
        guard !lock.withLock({ listenOnly }) else { throw CANError.listenOnly }
        let id = frame.extended ? String(format: "T%08X", frame.id) : String(format: "t%03X", frame.id)
        writeLine(id + String(frame.data.count) + frame.data.map { String(format: "%02X", $0) }.joined())
    }

    public func receive(timeout: Duration) async -> CANFrame? { await queue.next(timeout: timeout) }

    public func discardPending() { queue.removeAll() }

    private func writeLine(_ s: String) {
        let bytes = Array((s + "\r").utf8)
        bytes.withUnsafeBytes { _ = Darwin.write(fd, $0.baseAddress, $0.count) }
    }

    private func readLoop() {
        var buf = [UInt8](repeating: 0, count: 256)
        while lock.withLock({ running }) && fd >= 0 {
            let n = Darwin.read(fd, &buf, buf.count)
            if n <= 0 { if n < 0 && errno != EAGAIN { break }; usleep(1000); continue }
            for b in buf[0..<n] {
                if b == 0x0D || b == 0x0A {
                    if let f = SLCANTransport.parse(line) { queue.push(f) }
                    line.removeAll()
                } else if b == 0x07 {
                    line.removeAll()   // adapter reported an error for the last command
                } else {
                    line.append(b)
                }
            }
        }
    }

    /// Parses `tIIILDD…` (11-bit) or `TIIIIIIIILDD…` (29-bit) lines; timestamps are ignored.
    public static func parse(_ line: [UInt8]) -> CANFrame? {
        guard let kind = line.first, kind == UInt8(ascii: "t") || kind == UInt8(ascii: "T") else { return nil }
        let ext = kind == UInt8(ascii: "T")
        let idLen = ext ? 8 : 3
        let s = String(decoding: line, as: UTF8.self)
        let chars = Array(s.dropFirst())
        guard chars.count >= idLen + 1, let id = UInt32(String(chars[0..<idLen]), radix: 16),
              let dlc = Int(String(chars[idLen]), radix: 16), dlc <= 8, chars.count >= idLen + 1 + dlc * 2 else { return nil }
        var data: [UInt8] = []
        for i in 0..<dlc {
            let o = idLen + 1 + i * 2
            guard let b = UInt8(String(chars[o..<o + 2]), radix: 16) else { return nil }
            data.append(b)
        }
        return CANFrame(id: id, extended: ext, data: data)
    }
}
#endif
