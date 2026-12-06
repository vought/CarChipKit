// carchip-dump: read a CarChip memory space over USB with the read form of command 0d.
// Read-only: it only ever sends `0d 00 <space> <lo> <hi> 00 00 <len>`-shaped requests (op 00 = read).
// See Docs/PROTOCOL.md "0d: memory access".
//
// Build:  swiftc -O -o carchip-dump Tools/carchip-dump/main.swift
// Run:    ./carchip-dump <space-hex> <start-hex> <end-hex> <out.bin>
//   e.g.  ./carchip-dump 01 0000 10000 Captures/firmware-space01.bin
// Address layout (worked out 2026-11-26): payload = [00, space, 00, 00, addrLo, addrHi, length]
// — note the SDK's EEPROM read was `00 03 00 00 14 00 09`: bytes 2–3 zero, byte 4 low, byte 5 high.
import Foundation
import IOKit.hid

func crc8(_ bytes: [UInt8]) -> UInt8 {
    var c: UInt8 = 0xFF
    for b in bytes { c ^= b; for _ in 0..<8 { c = (c & 0x80) != 0 ? (c << 1) ^ 0x1D : c << 1 } }
    return c ^ 0xFF
}

let args = CommandLine.arguments
guard args.count == 5, let space = UInt8(args[1], radix: 16), let start = Int(args[2], radix: 16),
      let end = Int(args[3], radix: 16), end > start, end <= 0x10000 else {
    print("usage: carchip-dump <space-hex> <start-hex> <end-hex, max 10000> <out.bin>"); exit(2)
}
let outPath = args[4]
let chunk = 24

let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
IOHIDManagerSetDeviceMatchingMultiple(mgr, [[kIOHIDVendorIDKey: 0x1b87, kIOHIDProductIDKey: 0x0001],
                                            [kIOHIDVendorIDKey: 0x04b4, kIOHIDProductIDKey: 0x5500]] as CFArray)
IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
guard let dev = (IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice>)?.first else { print("CarChip not found"); exit(1) }
guard IOHIDDeviceOpen(dev, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else { print("open failed"); exit(1) }

final class Inbox { var reports: [[UInt8]] = [] }
let inbox = Inbox()
let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
IOHIDDeviceRegisterInputReportCallback(dev, buf, 64, { _, _, _, _, _, r, n in
    inbox.reports.append(Array(UnsafeBufferPointer(start: r, count: n)))
}, nil)
IOHIDDeviceScheduleWithRunLoop(dev, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
let feature: [UInt8] = [0x80, 0x25, 0x00, 0x00, 0x03]
_ = IOHIDDeviceSetReport(dev, kIOHIDReportTypeFeature, 0, feature, feature.count)
CFRunLoopRunInMode(.defaultMode, 0.3, false)

func read(_ addr: Int, _ len: Int) -> [UInt8]? {
    let payload: [UInt8] = [0x00, space, 0x00, 0x00, UInt8(addr & 0xff), UInt8(addr >> 8 & 0xff), UInt8(len)]
    precondition(payload[0] == 0x00, "read only")
    var frame: [UInt8] = [0x55, 0x0d, UInt8(payload.count)] + payload
    frame.append(crc8(frame))
    var out = [UInt8](repeating: 0, count: 32)
    out[0] = 0x20; out[1] = UInt8(frame.count)
    for (i, b) in frame.enumerated() { out[2 + i] = b }
    for _ in 0..<3 {
        inbox.reports.removeAll()
        guard IOHIDDeviceSetReport(dev, kIOHIDReportTypeOutput, 0, out, out.count) == kIOReturnSuccess else { continue }
        let deadline = Date().addingTimeInterval(1)
        while inbox.reports.isEmpty && Date() < deadline { CFRunLoopRunInMode(.defaultMode, 0.005, true) }
        guard let r = inbox.reports.first, r.count >= 4, r[0] == 0x55 else { continue }
        let n = Int(r[2])
        guard r[1] == 0x0e, n == len, r.count >= 4 + n, crc8(Array(r[0..<(3 + n)])) == r[3 + n] else {
            if r[1] != 0x0e { print(String(format: "\naddress %04x: reply code %02x, stopping", addr, r[1])); return nil }
            continue
        }
        return Array(r[3..<(3 + n)])
    }
    print(String(format: "\naddress %04x: no valid reply after 3 tries", addr))
    return nil
}

var data: [UInt8] = []
var addr = start
let t0 = Date()
while addr < end {
    let len = min(chunk, end - addr)
    guard let bytes = read(addr, len) else { break }
    data += bytes
    addr += len
    if (addr - start) % 0x400 == 0 || addr == end {
        print(String(format: "\r%04x / %04x  (%.0f s)", addr, end, Date().timeIntervalSince(t0)), terminator: "")
        fflush(stdout)
    }
}
IOHIDDeviceClose(dev, IOOptionBits(kIOHIDOptionsTypeNone))
try! Data(data).write(to: URL(fileURLWithPath: outPath))
print(String(format: "\nsaved %d bytes (%04x–%04x) to %@", data.count, start, start + data.count, outPath))
