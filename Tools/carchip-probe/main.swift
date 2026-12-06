// CarChip probe: configure the HID-serial bridge, send one read-only command,
// record every input report until the device goes quiet, optionally save them.
// See Docs/PROTOCOL.md.
//
// Build:  swiftc -O -o carchip-probe Tools/carchip-probe/main.swift
// Run:    ./carchip-probe <cmd-hex> [payload-hex] [--out file.txt] [--idle seconds]
//   e.g.  ./carchip-probe 02                 serial number + time (verified)
//         ./carchip-probe 18                 memory information
//         ./carchip-probe 03 --out dump.txt  download log buffer (multi-frame)
// The CarChip must be plugged in and NOT attached to a UTM VM.
// Only commands in `readOnly` below are sent; everything else is refused.
// Command codes that change the device (never add these): 08 09 0a 0b 13 16 1a 1c 1e 22 24 25
//
// Supported USB IDs: 1b87:0001 (Davis, newer units) and 04b4:5500 (Cypress bridge, older units).
//
// Framing taken from Davis SDK 1.0.6 (CarChip.dll / DavisHid.dll):
//   feature report (5 bytes): 80 25 00 00 03   -> 9600 baud, 8 data bits
//   output report (32 bytes): 20 <len> <data...> padded with zeros
//   CarChip frame: 55 <cmd> <len> <data...> <crc8 J1850>
import Foundation
import IOKit.hid

let readOnly: [UInt8: String] = [
    0x01: "configuration",
    0x02: "serial number + time",
    0x03: "download log buffer",
    0x06: "download log area (payload selects area)",
    0x15: "identity",
    0x17: "LED enabled?",
    0x18: "memory information",
    0x1d: "car type",
    0x1f: "beep enabled?",
    0x20: "trouble byte",
    0x21: "VIN mode enabled?",
]
let knownIDs: [(vid: Int, pid: Int)] = [(0x1b87, 0x0001), (0x04b4, 0x5500)]

func crc8(_ bytes: [UInt8]) -> UInt8 {
    var c: UInt8 = 0xFF
    for b in bytes {
        c ^= b
        for _ in 0..<8 { c = (c & 0x80) != 0 ? (c << 1) ^ 0x1D : c << 1 }
    }
    return c ^ 0xFF
}
func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined(separator: " ") }
func parseHex(_ s: String) -> [UInt8]? {
    let clean = s.replacingOccurrences(of: " ", with: "")
    guard clean.count % 2 == 0 else { return nil }
    var out: [UInt8] = []
    var i = clean.startIndex
    while i < clean.endIndex {
        let j = clean.index(i, offsetBy: 2)
        guard let b = UInt8(clean[i..<j], radix: 16) else { return nil }
        out.append(b); i = j
    }
    return out
}

// ---- arguments
var args = Array(CommandLine.arguments.dropFirst())
var outPath: String? = nil
var idle: Double = 2.0
if let i = args.firstIndex(of: "--out"), i + 1 < args.count { outPath = args[i + 1]; args.removeSubrange(i...i + 1) }
if let i = args.firstIndex(of: "--idle"), i + 1 < args.count { idle = Double(args[i + 1]) ?? idle; args.removeSubrange(i...i + 1) }
guard let cmdStr = args.first, let cmd = UInt8(cmdStr, radix: 16) else {
    print("usage: carchip-probe <cmd-hex> [payload-hex] [--out file] [--idle seconds]"); exit(2)
}
let payload = args.count > 1 ? (parseHex(args[1]) ?? []) : []
// 0d is memory access: header [op, space, a, a, a, a, length]; op 00 = read, 01 = write.
// Only the read form is allowed, and only with exactly the 7-byte header (no data bytes).
let what: String
if cmd == 0x0d {
    guard payload.count == 7, payload[0] == 0x00 else { print("refusing 0d: only the 7-byte read form (first byte 00) is allowed"); exit(2) }
    guard payload[6] <= 27 else { print("refusing 0d: read length must be at most 27"); exit(2) }
    what = "memory read"
} else {
    guard let w = readOnly[cmd] else { print(String(format: "refusing command %02x: not on the read-only list", cmd)); exit(2) }
    what = w
}
guard payload.count <= 26 else { print("payload too long for one report"); exit(2) }

// ---- device
let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
IOHIDManagerSetDeviceMatchingMultiple(mgr, knownIDs.map { [kIOHIDVendorIDKey: $0.vid, kIOHIDProductIDKey: $0.pid] } as CFArray)
IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
guard let set = IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice>, let dev = set.first else {
    print("CarChip not found (is it still attached to the VM?)"); exit(1)
}
let vid = IOHIDDeviceGetProperty(dev, kIOHIDVendorIDKey as CFString) as? Int ?? 0
let pid = IOHIDDeviceGetProperty(dev, kIOHIDProductIDKey as CFString) as? Int ?? 0
let r = IOHIDDeviceOpen(dev, IOOptionBits(kIOHIDOptionsTypeNone))
print(String(format: "device %04x:%04x open: %@", vid, pid, r == kIOReturnSuccess ? "ok" : String(format: "0x%08x", r)))

final class Log { var lines: [String] = []; var reports: [[UInt8]] = []; var last = Date() }
let log = Log()
let start = Date()
func record(_ s: String) { print(s); log.lines.append(s) }

let inBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
IOHIDDeviceRegisterInputReportCallback(dev, inBuf, 64, { _, _, _, _, _, report, len in
    let bytes = Array(UnsafeBufferPointer(start: report, count: len))
    log.reports.append(bytes); log.last = Date()
    record(String(format: "%8.3f IN  ", Date().timeIntervalSince(start)) + hex(bytes))
}, nil)
IOHIDDeviceScheduleWithRunLoop(dev, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)

let feature: [UInt8] = [0x80, 0x25, 0x00, 0x00, 0x03]
let fr = IOHIDDeviceSetReport(dev, kIOHIDReportTypeFeature, 0, feature, feature.count)
record("feature " + hex(feature) + " -> " + (fr == kIOReturnSuccess ? "ok" : String(format: "0x%08x", fr)))
CFRunLoopRunInMode(.defaultMode, 0.3, false)

var frame: [UInt8] = [0x55, cmd, UInt8(payload.count)] + payload
frame.append(crc8(frame))
var out = [UInt8](repeating: 0, count: 32)
out[0] = 0x20; out[1] = UInt8(frame.count)
for (i, b) in frame.enumerated() { out[2 + i] = b }
record(String(format: "command %02x (%@)", cmd, what))
let orr = IOHIDDeviceSetReport(dev, kIOHIDReportTypeOutput, 0, out, out.count)
record(String(format: "%8.3f OUT ", Date().timeIntervalSince(start)) + hex(out) + " -> " + (orr == kIOReturnSuccess ? "ok" : String(format: "0x%08x", orr)))
log.last = Date()

// keep listening until `idle` seconds pass without a report (max 10 minutes)
while Date().timeIntervalSince(log.last) < idle && Date().timeIntervalSince(start) < 600 {
    CFRunLoopRunInMode(.defaultMode, 0.1, false)
}
IOHIDDeviceClose(dev, IOOptionBits(kIOHIDOptionsTypeNone))
record("done: \(log.reports.count) input reports")

if let path = outPath {
    let header = "# carchip-probe \(Date()) device \(String(format: "%04x:%04x", vid, pid)) command \(String(format: "%02x", cmd)) payload \(hex(payload))\n"
    try? (header + log.lines.joined(separator: "\n") + "\n").write(toFile: path, atomically: true, encoding: .utf8)
    print("saved \(path)")
}
