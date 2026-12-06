// CarChip: proof-of-concept Mac app. Run with `swift run CarChipApp`.
// The screens live in CarChipUI (shared with the iOS app); this target adds the USB connection.
import SwiftUI
import AppKit
import CarChipKit
import CarChipHID
import CarChipUI

/// Reaches a CarChip over USB (both known USB IDs).
struct USBConnector: DeviceConnector {
    func availability() -> DeviceAvailability {
        if let d = HIDDeviceLocator.attachedDevices().first { return .available(HIDDeviceLocator.usbID(of: d)) }
        if let held = HIDDeviceLocator.usbDevicesHeldElsewhere().first { return .inUse(owner: held.owner) }
        return .none
    }

    func openSession() async throws -> (CarChipSession, USBDeviceID) {
        let link = try HIDBridgeLink.first()
        let session = CarChipSession(link: link)
        try await session.open()
        return (session, link.usbID)
    }
}

@main
struct CarChipApp: App {
    @State private var model = AppModel(connector: USBConnector())

    init() {
        // A SwiftPM executable has no app bundle; make it a regular foreground app.
        NSApplication.shared.setActivationPolicy(.regular)
        DispatchQueue.main.async { NSApplication.shared.activate(ignoringOtherApps: true) }
    }

    var body: some Scene {
        WindowGroup("CarChip") {
            RootView(model: model)
                .frame(minWidth: 820, minHeight: 560)
        }
    }
}
