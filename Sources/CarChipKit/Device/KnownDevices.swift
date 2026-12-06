import Foundation

/// How a CarChip variant is physically connected to the computer.
public enum LinkKind: String, Sendable, Codable {
    /// USB HID device bridging to the CarChip's serial port (32-byte reports, 9600 baud).
    case hidBridge
    /// Plain serial port (older serial-cable CarChips). Not implemented yet.
    case serial
}

/// A USB vendor/product ID pair that identifies CarChip hardware.
public struct USBDeviceID: Hashable, Sendable, Codable, CustomStringConvertible {
    public var vendorID: Int
    public var productID: Int

    public init(vendorID: Int, productID: Int) {
        self.vendorID = vendorID
        self.productID = productID
    }

    public var description: String {
        String(format: "%04x:%04x", vendorID, productID)
    }
}

/// One known CarChip hardware variant.
public struct KnownDevice: Sendable {
    public var usbID: USBDeviceID
    public var link: LinkKind
    public var note: String
}

/// The single table of supported hardware.
/// Add new variants here; everything else reads from this list.
/// The CarChip *model* (Basic, E/X, Pro, Fleet) comes from the identity reply, not from these IDs.
public enum KnownDevices {
    public static let all: [KnownDevice] = [
        KnownDevice(usbID: USBDeviceID(vendorID: 0x1b87, productID: 0x0001), link: .hidBridge,
                    note: "Davis Instruments bridge (e.g. CarChip Pro 8226)"),
        KnownDevice(usbID: USBDeviceID(vendorID: 0x04b4, productID: 0x5500), link: .hidBridge,
                    note: "Cypress bridge (older USB CarChips)"),
    ]

    public static var hidBridgeIDs: [USBDeviceID] {
        all.filter { $0.link == .hidBridge }.map(\.usbID)
    }

    public static func lookup(_ id: USBDeviceID) -> KnownDevice? {
        all.first { $0.usbID == id }
    }
}
