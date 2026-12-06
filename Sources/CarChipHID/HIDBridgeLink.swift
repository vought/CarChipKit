#if os(macOS)
import Foundation
import IOKit
import IOKit.hid
import CarChipKit

/// `CarChipLink` over the CarChip's USB HID-to-serial bridge (Docs/PROTOCOL.md §2).
///
/// - Setup: 5-byte feature report `80 25 00 00 03` (9600 baud, 8 data bits).
/// - Send: 32-byte output reports `20 <n> <up to 30 bytes>`, zero padded.
/// - Receive: each 32-byte input report is handed up as one chunk; the frame decoder skips padding.
///
/// I/O runs on a private dispatch queue, so no run loop is needed (works in CLIs and apps).
public final class HIDBridgeLink: CarChipLink, @unchecked Sendable {
    public static let reportSize = 32
    static let maxDataPerReport = 30
    static let bridgeSetup: [UInt8] = [0x80, 0x25, 0x00, 0x00, 0x03]

    public let device: IOHIDDevice
    public let usbID: USBDeviceID

    private let queue = DispatchQueue(label: "CarChipHID.io")
    private let incoming = ReceiveQueue()
    private let inputBuffer: UnsafeMutablePointer<UInt8>
    private let inputBufferSize = 64
    private let lock = NSLock()
    private var state: State = .closed
    private var cancelled: CheckedContinuation<Void, Never>?

    private enum State { case closed, open, closing }

    public init(device: IOHIDDevice) {
        self.device = device
        self.usbID = USBDeviceID(vendorID: HIDBridgeLink.intProperty(device, kIOHIDVendorIDKey),
                                 productID: HIDBridgeLink.intProperty(device, kIOHIDProductIDKey))
        inputBuffer = .allocate(capacity: inputBufferSize)
    }

    deinit {
        // close() waits for IOKit's cancel handler before returning, so the buffer is no longer in use.
        inputBuffer.deallocate()
    }

    // MARK: Discovery

    /// Opens the first attached CarChip with any known USB ID.
    /// Throws `.deviceInUse(owner:)` if one is attached but held by another process (e.g. UTM).
    public static func first() throws -> HIDBridgeLink {
        if let device = HIDDeviceLocator.attachedDevices().first {
            return HIDBridgeLink(device: device)
        }
        if let busy = HIDDeviceLocator.usbDevicesHeldElsewhere().first {
            throw CarChipError.deviceInUse(owner: busy.owner)
        }
        throw CarChipError.deviceNotFound
    }

    // MARK: CarChipLink

    public func open() async throws {
        let shouldOpen = lock.withLock {
            guard state == .closed else { return false }
            state = .open
            return true
        }
        guard shouldOpen else { return }

        let r = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
        guard r == kIOReturnSuccess else {
            lock.withLock { state = .closed }
            if let owner = HIDDeviceLocator.exclusiveOwner(of: usbID) { throw CarChipError.deviceInUse(owner: owner) }
            throw CarChipError.openFailed(String(format: "IOHIDDeviceOpen 0x%08x", r))
        }

        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(device, inputBuffer, inputBufferSize, { ctx, result, _, _, _, report, length in
            guard let ctx, result == kIOReturnSuccess else { return }
            let link = Unmanaged<HIDBridgeLink>.fromOpaque(ctx).takeUnretainedValue()
            link.incoming.push(Array(UnsafeBufferPointer(start: report, count: length)))
        }, context)
        IOHIDDeviceSetDispatchQueue(device, queue)
        IOHIDDeviceSetCancelHandler(device) { [weak self] in
            guard let self else { return }
            let waiter = self.lock.withLock {
                let w = self.cancelled
                self.cancelled = nil
                return w
            }
            waiter?.resume()
        }
        IOHIDDeviceActivate(device)

        try setReport(kIOHIDReportTypeFeature, HIDBridgeLink.bridgeSetup)
        try? await Task.sleep(for: .milliseconds(100))   // let the bridge apply the setting
        incoming.removeAll()
    }

    public func close() async {
        let shouldClose = lock.withLock {
            guard state == .open else { return false }
            state = .closing
            return true
        }
        guard shouldClose else { return }

        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            lock.withLock { cancelled = c }
            IOHIDDeviceCancel(device)
        }
        IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
        lock.withLock { state = .closed }
    }

    public func write(_ bytes: [UInt8]) async throws {
        let isOpen = lock.withLock { state == .open }
        guard isOpen else { throw CarChipError.notOpen }
        var offset = 0
        while offset < bytes.count {
            let n = min(HIDBridgeLink.maxDataPerReport, bytes.count - offset)
            var report = [UInt8](repeating: 0, count: HIDBridgeLink.reportSize)
            report[0] = 0x20
            report[1] = UInt8(n)
            report.replaceSubrange(2..<(2 + n), with: bytes[offset..<(offset + n)])
            try setReport(kIOHIDReportTypeOutput, report)
            offset += n
        }
    }

    public func receive(timeout: Duration) async throws -> [UInt8] {
        guard let chunk = await incoming.next(timeout: timeout) else { throw CarChipError.timeout(command: "receive") }
        return chunk
    }

    public func discardPending() { incoming.removeAll() }

    // MARK: Helpers

    private func setReport(_ type: IOHIDReportType, _ bytes: [UInt8]) throws {
        let r = bytes.withUnsafeBufferPointer { IOHIDDeviceSetReport(device, type, 0, $0.baseAddress!, $0.count) }
        guard r == kIOReturnSuccess else {
            throw CarChipError.ioFailed(String(format: "IOHIDDeviceSetReport 0x%08x", r))
        }
    }

    static func intProperty(_ device: IOHIDDevice, _ key: String) -> Int {
        (IOHIDDeviceGetProperty(device, key as CFString) as? NSNumber)?.intValue ?? 0
    }
}
#endif
