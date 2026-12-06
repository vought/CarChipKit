import Foundation
import Darwin

// MARK: - Serial Port Configuration

/// Communication error codes (from Davis SDK)
public enum CarChipError: Error {
    case portNotFound
    case failedToOpenPort
    case failedToConfigurePort
    case writeError
    case readTimeout
    case invalidCRC
    case unexpectedResponse
    case deviceNotConnected
    case commandFailed(String)
}

/// Serial port settings for CarChip communication
struct SerialPortSettings {
    let baudRate: speed_t = B9600  // Standard CarChip baud rate
    let dataBits: tcflag_t = CS8
    let parity: tcflag_t = 0  // No parity
    let stopBits: tcflag_t = 0  // 1 stop bit
    let timeout: UInt8 = 1  // 1/10 second timeout (100ms)
}

// MARK: - Serial Port Manager

/// Handles low-level serial communication with CarChip device
public class SerialPortManager {
    private var fileDescriptor: Int32 = -1
    private let settings = SerialPortSettings()
    private let queue = DispatchQueue(label: "com.carchip.serial", attributes: .concurrent)
    
    public init() {}
    
    deinit {
        closePort()
    }
    
    // MARK: - Port Discovery
    
    /// Discovers available USB serial ports
    /// Returns array of device paths like "/dev/tty.usbserial-XXXXXXXX"
    public func discoverUSBPorts() -> [String] {
        var ports: [String] = []
        let fileManager = FileManager.default
        
        // Check /dev directory for tty devices
        if let devContents = try? fileManager.contentsOfDirectory(atPath: "/dev") {
            for device in devContents {
                // Look for USB serial devices
                if device.hasPrefix("tty.usbserial") || device.hasPrefix("cu.usbserial") {
                    let path = "/dev/" + device
                    ports.append(path)
                }
            }
        }
        
        return ports.sorted()
    }
    
    /// Lists all serial ports available on the system
    public func discoverAllPorts() -> [String] {
        var ports: [String] = []
        let fileManager = FileManager.default
        
        if let devContents = try? fileManager.contentsOfDirectory(atPath: "/dev") {
            for device in devContents {
                // Look for any tty or cu device
                if device.hasPrefix("tty.") || device.hasPrefix("cu.") {
                    let path = "/dev/" + device
                    ports.append(path)
                }
            }
        }
        
        return ports.sorted()
    }
    
    // MARK: - Port Control
    
    /// Opens and configures a serial port
    /// - Parameter path: Device path (e.g., "/dev/tty.usbserial-XXXXXXXX")
    /// - Returns: true if successful
    public func openPort(_ path: String) -> Bool {
        queue.async(flags: .barrier) {
            // Don't open if already open
            guard self.fileDescriptor == -1 else { return }
            
            // Open the port
            let fd = open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
            guard fd >= 0 else {
                print("Failed to open port: \(path)")
                return
            }
            
            // Configure the port
            var termios = termios()
            guard tcgetattr(fd, &termios) == 0 else {
                print("Failed to get terminal attributes")
                close(fd)
                return
            }
            
            // Configure serial parameters
            termios.c_cflag = self.settings.dataBits | self.settings.stopBits | 
                             self.settings.parity | CREAD | CLOCAL
            termios.c_iflag = 0
            termios.c_oflag = 0
            termios.c_lflag = 0
            termios.c_cc[VMIN] = 0
            termios.c_cc[VTIME] = self.settings.timeout
            
            // Set baud rate
            guard cfsetspeed(&termios, self.settings.baudRate) == 0 else {
                print("Failed to set baud rate")
                close(fd)
                return
            }
            
            // Apply settings
            guard tcsetattr(fd, TCSANOW, &termios) == 0 else {
                print("Failed to set terminal attributes")
                close(fd)
                return
            }
            
            // Set non-blocking mode for reads
            fcntl(fd, F_SETFL, O_NONBLOCK)
            
            self.fileDescriptor = fd
            print("Opened port: \(path)")
        }
        
        // Wait a bit for the operation to complete
        usleep(100000)
        return fileDescriptor >= 0
    }
    
    /// Closes the serial port
    public func closePort() {
        queue.async(flags: .barrier) {
            if self.fileDescriptor >= 0 {
                close(self.fileDescriptor)
                self.fileDescriptor = -1
                print("Closed port")
            }
        }
        
        // Wait for close to complete
        usleep(50000)
    }
    
    /// Checks if a port is currently open
    public var isPortOpen: Bool {
        var result = false
        queue.sync {
            result = fileDescriptor >= 0
        }
        return result
    }
    
    // MARK: - Communication
    
    /// Sends raw data to the device
    /// - Parameter data: Bytes to send
    /// - Returns: true if all bytes were written
    public func sendData(_ data: Data) -> Bool {
        var result = false
        queue.async(flags: .barrier) {
            guard self.fileDescriptor >= 0 else {
                print("Port not open")
                return
            }
            
            let bytesWritten = data.withUnsafeBytes { buffer in
                write(self.fileDescriptor, buffer.baseAddress!, buffer.count)
            }
            
            result = (bytesWritten == data.count)
            if result {
                print("Sent \(bytesWritten) bytes")
            } else {
                print("Failed to send data. Expected \(data.count), wrote \(bytesWritten)")
            }
        }
        
        // Wait for write to complete
        usleep(10000)
        return result
    }
    
    /// Sends a command and waits for response
    /// - Parameters:
    ///   - command: Command bytes to send
    ///   - maxResponseLength: Maximum bytes to read (default 1024)
    ///   - timeout: How long to wait for response in seconds (default 2.0)
    /// - Returns: Response data if successful
    public func sendCommand(_ command: Data, 
                           maxResponseLength: Int = 1024,
                           timeout: TimeInterval = 2.0) throws -> Data {
        guard fileDescriptor >= 0 else {
            throw CarChipError.deviceNotConnected
        }
        
        // Send the command
        guard sendData(command) else {
            throw CarChipError.writeError
        }
        
        // Wait for response
        return try readResponse(maxLength: maxResponseLength, timeout: timeout)
    }
    
    /// Reads data from the device with timeout
    /// - Parameters:
    ///   - maxLength: Maximum bytes to read
    ///   - timeout: How long to wait for data in seconds
    /// - Returns: Data received
    public func readResponse(maxLength: Int = 1024, timeout: TimeInterval = 2.0) throws -> Data {
        var buffer = [UInt8](repeating: 0, count: maxLength)
        let startTime = Date()
        var totalBytesRead = 0
        
        while Date().timeIntervalSince(startTime) < timeout {
            let bytesRead = read(fileDescriptor, &buffer, maxLength - totalBytesRead)
            
            if bytesRead > 0 {
                totalBytesRead = bytesRead
                break
            } else if bytesRead < 0 {
                let errno_val = errno
                if errno_val != EAGAIN && errno_val != EWOULDBLOCK {
                    throw CarChipError.readTimeout
                }
            }
            
            // Small sleep to avoid busy-waiting
            usleep(10000)
        }
        
        guard totalBytesRead > 0 else {
            throw CarChipError.readTimeout
        }
        
        let responseData = Data(buffer.prefix(totalBytesRead))
        print("Received \(totalBytesRead) bytes")
        return responseData
    }
    
    /// Reads available data without blocking
    /// - Parameter maxLength: Maximum bytes to read
    /// - Returns: Data that was available (may be empty)
    public func readAvailable(maxLength: Int = 1024) -> Data {
        guard fileDescriptor >= 0 else { return Data() }
        
        var buffer = [UInt8](repeating: 0, count: maxLength)
        let bytesRead = read(fileDescriptor, &buffer, maxLength)
        
        if bytesRead > 0 {
            return Data(buffer.prefix(bytesRead))
        }
        
        return Data()
    }
    
    // MARK: - Utility
    
    /// Sends a break signal to reset the device
    public func sendBreak() {
        guard fileDescriptor >= 0 else { return }
        tcsendbreak(fileDescriptor, 0)
    }
    
    /// Drains the input buffer
    public func drainInput() {
        guard fileDescriptor >= 0 else { return }
        tcflush(fileDescriptor, TCIFLUSH)
    }
}

// MARK: - Protocol Frame Builder

/// Builds command frames for the CarChip device
public struct CarChipFrame {
    // Placeholder for frame structure - will be completed in Phase 2
    // based on reverse-engineered protocol
    
    /// Basic command frame structure
    public struct Command {
        let opcode: UInt8
        let payload: Data
        
        /// Builds complete frame with headers/checksums
        func buildFrame() -> Data {
            var frame = Data()
            
            // Frame structure to be determined from protocol analysis
            // Likely: [HEADER] [OPCODE] [LENGTH] [PAYLOAD] [CHECKSUM]
            
            return frame
        }
    }
    
    /// Validates a response frame
    static func validateResponse(_ data: Data) -> Bool {
        // Will implement CRC checking here in Phase 2
        return data.count > 0
    }
}

// MARK: - Example Usage / Testing

/// Example test harness showing Phase 1 capabilities
public class CarChipSerialTest {
    public static func runDiscovery() {
        let manager = SerialPortManager()
        
        print("=== USB Serial Port Discovery ===")
        let usbPorts = manager.discoverUSBPorts()
        if usbPorts.isEmpty {
            print("No USB serial ports found")
        } else {
            print("Found USB ports:")
            for port in usbPorts {
                print("  • \(port)")
            }
        }
        
        print("\n=== All Serial Ports ===")
        let allPorts = manager.discoverAllPorts()
        print("Found \(allPorts.count) total serial port(s):")
        for port in allPorts {
            print("  • \(port)")
        }
    }
    
    public static func testConnection(_ portPath: String) {
        let manager = SerialPortManager()
        
        print("=== Testing Connection ===")
        print("Connecting to: \(portPath)")
        
        guard manager.openPort(portPath) else {
            print("Failed to open port")
            return
        }
        
        defer { manager.closePort() }
        
        print("Connected! Port is open")
        print("Draining input buffer...")
        manager.drainInput()
        
        print("\nSending test data (8 bytes of zeros)...")
        let testData = Data(repeating: 0x00, count: 8)
        let success = manager.sendData(testData)
        print("Send result: \(success)")
        
        print("\nWaiting for response (timeout: 1 second)...")
        do {
            let response = try manager.readResponse(timeout: 1.0)
            print("Got response: \(response.count) bytes")
            print("Data (hex): \(response.map { String(format: "%02X", $0) }.joined(separator: " "))")
        } catch {
            print("No response received: \(error)")
        }
    }
}
