import Foundation
import IOKit
import IOKit.hid

// MARK: - Constants

let CARCHIP_VENDOR_ID: UInt32 = 0x1b87
let CARCHIP_PRODUCT_ID: UInt32 = 0x0001
let CARCHIP_REPORT_SIZE = 32

// MARK: - Error Types

public enum CarChipError: Error, CustomStringConvertible {
    case deviceNotFound
    case deviceOpenFailed
    case sendFailed
    case receiveFailed
    case invalidReport
    case timeout
    case deviceDisconnected
    case ioKitError(String)
    
    public var description: String {
        switch self {
        case .deviceNotFound:
            return "CarChip device not found"
        case .deviceOpenFailed:
            return "Failed to open device"
        case .sendFailed:
            return "Failed to send data"
        case .receiveFailed:
            return "Failed to receive data"
        case .invalidReport:
            return "Invalid HID report"
        case .timeout:
            return "Operation timed out"
        case .deviceDisconnected:
            return "Device disconnected"
        case .ioKitError(let msg):
            return "IOKit error: \(msg)"
        }
    }
}

// MARK: - HID Device Manager

public class CarChipHIDManager {
    private var deviceRef: IOHIDDeviceRef?
    private let queue = DispatchQueue(label: "com.carchip.hid", attributes: .concurrent)
    private var isConnected = false
    
    public init() {}
    
    deinit {
        closeDevice()
    }
    
    // MARK: - Device Discovery
    
    /// Find CarChip devices connected to the system
    public func discoverDevices() -> [String] {
        var devices: [String] = []
        
        // Create HID manager
        guard let hidManager = IOHIDManagerCreate(kCFAllocatorDefault, kIOHIDOptionsTypeNone) else {
            return devices
        }
        
        // Set device matching criteria
        let matchingDict: [String: Any] = [
            kIOHIDVendorIDKey: CARCHIP_VENDOR_ID,
            kIOHIDProductIDKey: CARCHIP_PRODUCT_ID
        ]
        
        IOHIDManagerSetDeviceMatching(hidManager, matchingDict as CFDictionary)
        
        // Open manager
        let result = IOHIDManagerOpen(hidManager, kIOHIDOptionsTypeNone)
        guard result == kIOReturnSuccess else {
            CFRelease(hidManager)
            return devices
        }
        
        // Copy devices
        let deviceSet = IOHIDManagerCopyDevices(hidManager)
        if let deviceSet = deviceSet as? Set<IOHIDDevice> {
            for device in deviceSet {
                let serial = (IOHIDDeviceGetProperty(device, kIOHIDSerialNumberKey as CFString) as? String) ?? "Unknown"
                let productName = (IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String) ?? "CarChip"
                let deviceDesc = "\(productName) (Serial: \(serial))"
                devices.append(deviceDesc)
            }
        }
        
        IOHIDManagerClose(hidManager, kIOHIDOptionsTypeNone)
        CFRelease(hidManager)
        
        return devices
    }
    
    /// Find and open the first available CarChip device
    public func openDevice() throws {
        try queue.sync {
            // Create HID manager
            guard let hidManager = IOHIDManagerCreate(kCFAllocatorDefault, kIOHIDOptionsTypeNone) else {
                throw CarChipError.ioKitError("Failed to create HID manager")
            }
            
            // Set device matching criteria
            let matchingDict: [String: Any] = [
                kIOHIDVendorIDKey: CARCHIP_VENDOR_ID,
                kIOHIDProductIDKey: CARCHIP_PRODUCT_ID
            ]
            
            IOHIDManagerSetDeviceMatching(hidManager, matchingDict as CFDictionary)
            
            // Open manager
            let result = IOHIDManagerOpen(hidManager, kIOHIDOptionsTypeNone)
            guard result == kIOReturnSuccess else {
                CFRelease(hidManager)
                throw CarChipError.deviceOpenFailed
            }
            
            // Find device
            let deviceSet = IOHIDManagerCopyDevices(hidManager)
            guard let deviceSet = deviceSet as? Set<IOHIDDevice>, !deviceSet.isEmpty else {
                IOHIDManagerClose(hidManager, kIOHIDOptionsTypeNone)
                CFRelease(hidManager)
                throw CarChipError.deviceNotFound
            }
            
            // Get first device
            guard let device = deviceSet.first else {
                IOHIDManagerClose(hidManager, kIOHIDOptionsTypeNone)
                CFRelease(hidManager)
                throw CarChipError.deviceNotFound
            }
            
            // Open device
            let openResult = IOHIDDeviceOpen(device, kIOHIDOptionsTypeNone)
            guard openResult == kIOReturnSuccess else {
                IOHIDManagerClose(hidManager, kIOHIDOptionsTypeNone)
                CFRelease(hidManager)
                throw CarChipError.deviceOpenFailed
            }
            
            self.deviceRef = device
            self.isConnected = true
            
            // Don't release the manager yet - keep reference
            print("✅ Connected to CarChip device")
        }
    }
    
    /// Close the device connection
    public func closeDevice() {
        queue.async(flags: .barrier) {
            if let device = self.deviceRef {
                IOHIDDeviceClose(device, kIOHIDOptionsTypeNone)
                self.deviceRef = nil
                self.isConnected = false
                print("✅ Disconnected from CarChip device")
            }
        }
    }
    
    /// Check if device is connected
    public var isDeviceConnected: Bool {
        var result = false
        queue.sync {
            result = isConnected && deviceRef != nil
        }
        return result
    }
    
    // MARK: - Communication
    
    /// Send a command to the device (up to 32 bytes)
    public func sendCommand(_ data: Data) throws {
        guard isDeviceConnected else {
            throw CarChipError.deviceNotConnected
        }
        
        var reportData = Data(repeating: 0, count: CARCHIP_REPORT_SIZE)
        reportData.replaceSubrange(0..<min(data.count, CARCHIP_REPORT_SIZE), with: data)
        
        let result = try queue.sync {
            return reportData.withUnsafeBytes { buffer in
                IOHIDDeviceSetReport(
                    self.deviceRef!,
                    kIOHIDReportTypeOutput,
                    0,  // Report ID
                    buffer.baseAddress!,
                    CARCHIP_REPORT_SIZE
                )
            }
        }
        
        guard result == kIOReturnSuccess else {
            throw CarChipError.sendFailed
        }
        
        print("✅ Sent \(data.count) bytes")
    }
    
    /// Read response from device (blocks up to timeout seconds)
    public func readResponse(timeout: TimeInterval = 2.0) throws -> Data {
        guard isDeviceConnected else {
            throw CarChipError.deviceNotConnected
        }
        
        let startTime = Date()
        
        while Date().timeIntervalSince(startTime) < timeout {
            var reportBuffer = [UInt8](repeating: 0, count: CARCHIP_REPORT_SIZE)
            var reportLength = CARCHIP_REPORT_SIZE
            
            let result = try queue.sync {
                return IOHIDDeviceGetReport(
                    self.deviceRef!,
                    kIOHIDReportTypeInput,
                    0,  // Report ID
                    &reportBuffer,
                    &reportLength
                )
            }
            
            if result == kIOReturnSuccess && reportLength > 0 {
                let responseData = Data(reportBuffer.prefix(reportLength))
                print("✅ Received \(reportLength) bytes")
                return responseData
            }
            
            // Small sleep to avoid busy-waiting
            usleep(100000)  // 100ms
        }
        
        throw CarChipError.timeout
    }
    
    /// Send command and wait for response in one operation
    public func sendCommandAndRead(_ command: Data, timeout: TimeInterval = 2.0) throws -> Data {
        try sendCommand(command)
        usleep(100000)  // Small delay for device to process
        return try readResponse(timeout: timeout)
    }
    
    // MARK: - Device Info
    
    /// Get device serial number
    public func getSerialNumber() -> String? {
        guard let device = deviceRef else { return nil }
        return IOHIDDeviceGetProperty(device, kIOHIDSerialNumberKey as CFString) as? String
    }
    
    /// Get device product name
    public func getProductName() -> String? {
        guard let device = deviceRef else { return nil }
        return IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String
    }
    
    /// Get device manufacturer
    public func getManufacturer() -> String? {
        guard let device = deviceRef else { return nil }
        return IOHIDDeviceGetProperty(device, kIOHIDManufacturerKey as CFString) as? String
    }
}

// MARK: - Test Suite

public class CarChipHIDTest {
    
    public static func runDiscovery() {
        print("=== CarChip Device Discovery ===\n")
        
        let manager = CarChipHIDManager()
        let devices = manager.discoverDevices()
        
        if devices.isEmpty {
            print("❌ No CarChip devices found")
            return
        }
        
        print("✅ Found \(devices.count) device(s):")
        for (index, device) in devices.enumerated() {
            print("   \(index + 1). \(device)")
        }
    }
    
    public static func testConnection() {
        print("=== Testing Connection ===\n")
        
        let manager = CarChipHIDManager()
        
        do {
            try manager.openDevice()
            
            if let serial = manager.getSerialNumber() {
                print("Serial: \(serial)")
            }
            if let product = manager.getProductName() {
                print("Product: \(product)")
            }
            if let manufacturer = manager.getManufacturer() {
                print("Manufacturer: \(manufacturer)")
            }
            
            manager.closeDevice()
            print("\n✅ Connection test successful")
        } catch {
            print("❌ Connection failed: \(error)")
        }
    }
    
    public static func testSendReceive() {
        print("=== Testing Send/Receive ===\n")
        
        let manager = CarChipHIDManager()
        
        do {
            try manager.openDevice()
            defer { manager.closeDevice() }
            
            // Send probe command
            let probe = Data([0x00, 0x00, 0x00, 0x00])
            print("Sending probe: 00 00 00 00")
            
            do {
                let response = try manager.readResponse(timeout: 2.0)
                print("✅ Got response: \(response.count) bytes")
                printHex(response)
            } catch CarChipError.timeout {
                print("⏱️ No response (timeout)")
            }
        } catch {
            print("❌ Error: \(error)")
        }
    }
    
    public static func probeDevice() {
        print("=== Device Probe ===\n")
        
        let manager = CarChipHIDManager()
        
        do {
            try manager.openDevice()
            defer { manager.closeDevice() }
            
            let probes: [(name: String, data: Data)] = [
                ("All zeros (4 bytes)", Data([0x00, 0x00, 0x00, 0x00])),
                ("All ones (4 bytes)", Data([0xFF, 0xFF, 0xFF, 0xFF])),
                ("Zeros (8 bytes)", Data(repeating: 0x00, count: 8)),
                ("Version request?", Data([0x01, 0x00, 0x00, 0x00])),
            ]
            
            for (name, probeData) in probes {
                print("Probe: \(name)")
                print("Sending: \(probeData.map { String(format: "%02X", $0) }.joined(separator: " "))")
                
                do {
                    try manager.sendCommand(probeData)
                    let response = try manager.readResponse(timeout: 1.0)
                    print("✅ Response: \(response.count) bytes")
                    if response.count <= 32 {
                        printHex(response)
                    }
                } catch {
                    print("❌ No response")
                }
                
                sleep(1)
            }
        } catch {
            print("❌ Error: \(error)")
        }
    }
    
    public static func interactiveTerminal() {
        print("=== Interactive Terminal ===\n")
        
        let manager = CarChipHIDManager()
        
        do {
            try manager.openDevice()
            defer { manager.closeDevice() }
            
            print("✅ Connected. Type hex commands (space-separated bytes)")
            print("   Example: 01 02 03")
            print("   Type 'quit' to exit\n")
            
            while true {
                print("> ", terminator: "")
                fflush(stdout)
                
                guard let input = readLine() else { break }
                
                if input.trimmingCharacters(in: .whitespaces).lowercased() == "quit" {
                    break
                }
                
                let parts = input.split(separator: " ")
                var bytes: [UInt8] = []
                
                for part in parts {
                    if let byte = UInt8(part, radix: 16) {
                        bytes.append(byte)
                    }
                }
                
                if bytes.isEmpty { continue }
                
                let data = Data(bytes)
                print("Sending \(data.count) bytes...")
                
                do {
                    try manager.sendCommand(data)
                    let response = try manager.readResponse(timeout: 2.0)
                    print("Response: \(response.count) bytes")
                    printHex(response)
                } catch {
                    print("Error: \(error)")
                }
            }
        } catch {
            print("❌ Error: \(error)")
        }
    }
}

// MARK: - Helper Functions

func printHex(_ data: Data, prefix: String = "  ") {
    let hex = data.map { String(format: "%02X", $0) }.joined(separator: " ")
    print(prefix + hex)
    
    var ascii = ""
    for byte in data {
        if byte >= 32 && byte < 127 {
            ascii.append(Character(UnicodeScalar(byte)))
        } else {
            ascii.append(".")
        }
    }
    print(prefix + "[\(ascii)]")
}
