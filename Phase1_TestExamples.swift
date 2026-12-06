import Foundation

// MARK: - Phase 1 Example: Simple Port Discovery

/// Example 1: Discover all available serial ports
func example1_discoverPorts() {
    print("=== Example 1: Port Discovery ===\n")
    
    let manager = SerialPortManager()
    
    // Find USB serial ports (most likely for CarChip)
    let usbPorts = manager.discoverUSBPorts()
    print("USB Serial Ports Found: \(usbPorts.count)")
    for port in usbPorts {
        print("  • \(port)")
    }
    
    print("\nAll Serial Ports: \(manager.discoverAllPorts().count)")
}

// MARK: - Phase 1 Example: Connect and Detect Device

/// Example 2: Attempt connection to a port
func example2_connectToPort(_ portPath: String) {
    print("=== Example 2: Connect to Port ===\n")
    
    let manager = SerialPortManager()
    
    print("Attempting to open: \(portPath)")
    guard manager.openPort(portPath) else {
        print("❌ Failed to open port")
        return
    }
    
    print("✅ Port opened successfully")
    print("   Port is open: \(manager.isPortOpen)")
    
    // Clean up
    manager.closePort()
    print("✅ Port closed")
}

// MARK: - Phase 1 Example: Send Raw Data

/// Example 3: Send raw data and read response
func example3_sendRawData(_ portPath: String) {
    print("=== Example 3: Send Raw Data ===\n")
    
    let manager = SerialPortManager()
    
    guard manager.openPort(portPath) else {
        print("❌ Failed to open port")
        return
    }
    
    defer { manager.closePort() }
    
    print("Port opened, draining any existing data...")
    manager.drainInput()
    sleep(1)
    
    // Try sending a probe message (exact format TBD from protocol analysis)
    print("\nSending 8-byte probe sequence: 00 00 00 00 00 00 00 00")
    let probe = Data(repeating: 0x00, count: 8)
    
    if manager.sendData(probe) {
        print("✅ Data sent")
        
        print("\nWaiting for response (2 second timeout)...")
        do {
            let response = try manager.readResponse(timeout: 2.0)
            print("✅ Received \(response.count) bytes")
            printHex(response)
        } catch {
            print("❌ No response: \(error)")
        }
    } else {
        print("❌ Failed to send data")
    }
}

// MARK: - Phase 1 Example: Multiple Read Attempts

/// Example 4: Try multiple commands to probe the device
func example4_probeDevice(_ portPath: String) {
    print("=== Example 4: Device Probe ===\n")
    
    let manager = SerialPortManager()
    
    guard manager.openPort(portPath) else {
        print("❌ Failed to open port")
        return
    }
    
    defer { manager.closePort() }
    
    manager.drainInput()
    sleep(1)
    
    // Test different probe sequences
    let probes: [(name: String, data: Data)] = [
        ("Null sequence (8 bytes)", Data(repeating: 0x00, count: 8)),
        ("0xFF sequence (8 bytes)", Data(repeating: 0xFF, count: 8)),
        ("Version query attempt", Data([0x01, 0x00, 0x00, 0x00])),
    ]
    
    for (name, probeData) in probes {
        print("\nProbe: \(name)")
        print("Sending: \(probeData.map { String(format: "%02X", $0) }.joined(separator: " "))")
        
        if manager.sendData(probeData) {
            do {
                let response = try manager.readResponse(maxLength: 256, timeout: 1.0)
                print("✅ Response: \(response.count) bytes")
                if response.count <= 32 {
                    printHex(response)
                } else {
                    print(response.map { String(format: "%02X", $0) }.prefix(32).joined(separator: " ") + "...")
                }
            } catch {
                print("⏱️ Timeout")
            }
        } else {
            print("❌ Send failed")
        }
        
        sleep(1)
    }
}

// MARK: - Phase 1 Example: Interactive Terminal

/// Example 5: Simple interactive terminal for manual testing
func example5_interactiveTerminal(_ portPath: String) {
    print("=== Example 5: Interactive Terminal ===\n")
    
    let manager = SerialPortManager()
    
    guard manager.openPort(portPath) else {
        print("❌ Failed to open port")
        return
    }
    
    defer { manager.closePort() }
    
    print("✅ Port opened. Type commands below.")
    print("   Format: hex pairs separated by spaces (e.g., '01 02 03')")
    print("   Type 'quit' to exit, 'clear' to clear buffer\n")
    
    while true {
        print("> ", terminator: "")
        fflush(stdout)
        
        guard let input = readLine() else { break }
        
        let trimmed = input.trimmingCharacters(in: .whitespaces)
        
        if trimmed.lowercased() == "quit" {
            break
        }
        
        if trimmed.lowercased() == "clear" {
            manager.drainInput()
            print("✅ Buffer cleared")
            continue
        }
        
        // Parse hex input
        let parts = trimmed.split(separator: " ")
        var bytes: [UInt8] = []
        
        for part in parts {
            if let byte = UInt8(part, radix: 16) {
                bytes.append(byte)
            } else {
                print("❌ Invalid hex: \(part)")
                continue
            }
        }
        
        if bytes.isEmpty { continue }
        
        let data = Data(bytes)
        print("Sending \(data.count) bytes: \(data.map { String(format: "%02X", $0) }.joined(separator: " "))")
        
        if manager.sendData(data) {
            do {
                let response = try manager.readResponse(timeout: 2.0)
                print("Response: \(response.count) bytes")
                printHex(response)
            } catch {
                print("Timeout: \(error)")
            }
        }
    }
    
    print("\n✅ Session closed")
}

// MARK: - Helper Functions

/// Pretty-print hex data
func printHex(_ data: Data, prefix: String = "  ") {
    let hex = data.map { String(format: "%02X", $0) }.joined(separator: " ")
    print(prefix + hex)
    
    // Also print ASCII representation if printable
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

// MARK: - Main Entry Point

print("""
╔════════════════════════════════════════════════════════════╗
║         CarChip Phase 1: Serial Communication             ║
║              Proof of Concept Test Suite                   ║
╚════════════════════════════════════════════════════════════╝
""")

// Run discovery automatically
print("\n[Auto-running discovery...]\n")
example1_discoverPorts()

let manager = SerialPortManager()
let usbPorts = manager.discoverUSBPorts()

if usbPorts.isEmpty {
    print("""
    
    ⚠️  No USB serial ports found.
    
    To test Phase 1:
    1. Connect your CarChip device via USB
    2. Run the test script again
    3. Or modify the examples to use a specific port path
    
    Available examples:
    • example1_discoverPorts()                    - List all ports
    • example2_connectToPort(portPath)            - Test connection
    • example3_sendRawData(portPath)              - Send & receive
    • example4_probeDevice(portPath)              - Multiple probes
    • example5_interactiveTerminal(portPath)      - Manual testing
    """)
} else {
    print("""
    
    ✅ Found \(usbPorts.count) USB port(s):
    """)
    for port in usbPorts {
        print("   • \(port)")
    }
    
    print("""
    
    To test with your CarChip, uncomment one of these:
    """)
    for port in usbPorts {
        print("    // example2_connectToPort(\"\(port)\")")
        print("    // example3_sendRawData(\"\(port)\")")
        print("    // example4_probeDevice(\"\(port)\")")
        print("    // example5_interactiveTerminal(\"\(port)\")")
    }
}

print("""

Phase 1 Goals Achieved:
  ✅ Port discovery (USB and all serial)
  ✅ Port opening and configuration (9600 baud, 8N1)
  ✅ Send raw data
  ✅ Read responses with timeout
  ✅ Error handling
  ✅ Non-blocking I/O

Next Phase (Phase 2):
  → Implement protocol frame structure
  → CRC validation
  → Command/response parsing
  → Device state machine

Phase 3:
  → High-level CarChip API (GetVersion, Download, etc.)
  → Data model structures (TripRecord, etc.)
  → Export functionality
""")
