#if os(macOS)
import Foundation
import IOKit
import IOKit.hid
import IOKit.usb
import CarChipKit

/// Finds CarChips by the USB IDs in `KnownDevices`, and explains why one can't be used.
public enum HIDDeviceLocator {
    /// A CarChip on the USB bus that macOS can't open because another process holds it.
    public struct HeldDevice: Sendable {
        public var usbID: USBDeviceID
        public var owner: String
    }

    /// CarChip HID devices macOS currently exposes (i.e. not held by a VM).
    public static func attachedDevices() -> [IOHIDDevice] {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatchingMultiple(manager, matchingDictionaries() as CFArray)
        let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []
        return Array(devices)
    }

    /// The USB vendor/product ID of an attached device.
    public static func usbID(of device: IOHIDDevice) -> USBDeviceID {
        USBDeviceID(vendorID: HIDBridgeLink.intProperty(device, kIOHIDVendorIDKey),
                    productID: HIDBridgeLink.intProperty(device, kIOHIDProductIDKey))
    }

    /// CarChips present on the USB bus but claimed exclusively by another process.
    public static func usbDevicesHeldElsewhere() -> [HeldDevice] {
        KnownDevices.hidBridgeIDs.compactMap { id in
            exclusiveOwner(of: id).map { HeldDevice(usbID: id, owner: $0) }
        }
    }

    /// The process holding a USB device exclusively, if any, e.g. "UTM (pid 40555)".
    public static func exclusiveOwner(of id: USBDeviceID) -> String? {
        guard let matching = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary? else { return nil }
        matching["idVendor"] = id.vendorID
        matching["idProduct"] = id.productID
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            if let owner = IORegistryEntryCreateCFProperty(service, "UsbExclusiveOwner" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? String {
                return prettyOwner(owner)
            }
        }
        return nil
    }

    /// "pid 40555, UTM" → "UTM (pid 40555)".
    static func prettyOwner(_ raw: String) -> String {
        let parts = raw.split(separator: ",", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.count == 2, parts[0].hasPrefix("pid ") { return "\(parts[1]) (\(parts[0]))" }
        return raw
    }

    static func matchingDictionaries() -> [[String: Int]] {
        KnownDevices.hidBridgeIDs.map { [kIOHIDVendorIDKey: $0.vendorID, kIOHIDProductIDKey: $0.productID] }
    }
}

/// Attach/detach notifications for CarChips with any known USB ID.
public final class HIDDeviceMonitor: @unchecked Sendable {
    public enum Event: Sendable {
        case attached(USBDeviceID)
        case detached(USBDeviceID)
    }

    private let manager: IOHIDManager
    private let queue = DispatchQueue(label: "CarChipHID.monitor")
    private var continuation: AsyncStream<Event>.Continuation?

    public init() {
        manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    /// Starts monitoring. Devices already attached are reported first.
    public func events() -> AsyncStream<Event> {
        AsyncStream { continuation in
            self.continuation = continuation
            IOHIDManagerSetDeviceMatchingMultiple(manager, HIDDeviceLocator.matchingDictionaries() as CFArray)
            let ctx = Unmanaged.passUnretained(self).toOpaque()
            IOHIDManagerRegisterDeviceMatchingCallback(manager, { ctx, _, _, device in
                guard let ctx else { return }
                Unmanaged<HIDDeviceMonitor>.fromOpaque(ctx).takeUnretainedValue().emit(HIDDeviceMonitor.Event.attached, device)
            }, ctx)
            IOHIDManagerRegisterDeviceRemovalCallback(manager, { ctx, _, _, device in
                guard let ctx else { return }
                Unmanaged<HIDDeviceMonitor>.fromOpaque(ctx).takeUnretainedValue().emit(HIDDeviceMonitor.Event.detached, device)
            }, ctx)
            IOHIDManagerSetDispatchQueue(manager, queue)
            IOHIDManagerSetCancelHandler(manager) {}
            IOHIDManagerActivate(manager)
            continuation.onTermination = { [self] _ in IOHIDManagerCancel(self.manager) }
        }
    }

    private func emit(_ make: (USBDeviceID) -> Event, _ device: IOHIDDevice) {
        let id = USBDeviceID(vendorID: HIDBridgeLink.intProperty(device, kIOHIDVendorIDKey),
                             productID: HIDBridgeLink.intProperty(device, kIOHIDProductIDKey))
        continuation?.yield(make(id))
    }
}
#endif
