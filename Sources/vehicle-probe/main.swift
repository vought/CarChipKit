// vehicle-probe: read-only CAN discovery for Toyota/Lexus. Tested against the simulated bus only.
//
//   vehicle-probe ports                         list serial ports that could be a CAN adapter
//   vehicle-probe monitor PORT [SECONDS]        listen-only: which IDs the bus carries (never transmits)
//   vehicle-probe scan PORT [--gateway]         ask every diagnostic ID 700–7F7 (and with --gateway,
//                                               every 750 sub-address) for identification
//   vehicle-probe read PORT ID [SUB]            identification, trouble codes, local IDs 01–FF of one ECU
//   vehicle-probe demo                          run scan + read against a simulated LX570 bus
//
// Read-only by construction: only KWP services 1A, 21, 22, 13, 17, 18, 3E can be sent
// (VehicleKit.KWPClient). Nothing clears codes, changes sessions, runs routines or moves actuators.
// Every run is saved as JSON in ./Captures/vehicle/.
//
// Before transmitting on a real car: vehicle parked, ignition ON, engine OFF, nobody at the wheel.
import Foundation
import VehicleKit
import VehicleSerial

func fail(_ s: String) -> Never { FileHandle.standardError.write(Data((s + "\n").utf8)); exit(1) }

func save(_ capture: VehicleCapture, _ name: String) {
    let dir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Captures/vehicle")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd HHmmss"
    let url = dir.appendingPathComponent("\(f.string(from: Date())) \(name).json")
    do { try capture.write(to: url); print("Saved \(url.path)") } catch { print("Couldn't save: \(error)") }
}

func confirmTransmit() {
    guard !CommandLine.arguments.contains("--yes") else { return }
    print("""
    This sends read-only diagnostic requests on the vehicle's CAN bus.
    Vehicle parked, ignition ON, engine OFF? Type 'go' to continue:
    """, terminator: "")
    guard readLine()?.trimmingCharacters(in: .whitespaces) == "go" else { print("Cancelled."); exit(0) }
}

func show(_ responders: [Responder]) {
    for r in responders {
        let text = String(decoding: r.reply.filter { (0x20...0x7e).contains($0) }, as: UTF8.self)
        let hex = r.reply.map { String(format: "%02X", $0) }.joined(separator: " ")
        print("  \(r.address)  \(r.positive ? "answers" : "present (refused ID request)")  \(hex)  \(text)")
    }
    print("\(responders.count) responders")
}

var args = Array(CommandLine.arguments.dropFirst()).filter { $0 != "--yes" }
guard let command = args.first else {
    print("usage: vehicle-probe ports | monitor PORT [SECONDS] | scan PORT [--gateway] | read PORT ID [SUB] | demo")
    exit(2)
}
args.removeFirst()

switch command {
case "ports":
    let ports = SLCANTransport.candidatePorts()
    print(ports.isEmpty ? "No serial CAN adapters found." : ports.joined(separator: "\n"))

case "monitor":
    guard let port = args.first else { fail("usage: vehicle-probe monitor PORT [SECONDS]") }
    let seconds = args.count > 1 ? Int(args[1]) ?? 30 : 30
    let bus = SLCANTransport(path: port)
    do { try await bus.open(bitrate: 500_000, listenOnly: true) } catch { fail("\(error)") }
    print("Listening (listen-only, 500 kbit/s) for \(seconds) s…")
    let d = Discovery(transport: bus)
    let ids = await d.monitor(for: .seconds(seconds))
    await bus.close()
    for i in ids {
        print(String(format: "  %03X  %6d frames  %@  last: %@", i.id, i.count,
                     i.meanPeriodMs.map { String(format: "every %.0f ms", $0) } ?? "once", i.lastData))
    }
    var cap = VehicleCapture(); cap.monitor = ids; cap.frames = d.loggedFrames
    save(cap, "monitor")

case "scan", "demo":
    let bus: any CANTransport
    if command == "demo" {
        bus = SimulatedBus.exampleLX570()
        print("Simulated LX570 bus (the VGRS address in it is made up).")
    } else {
        guard let port = args.first else { fail("usage: vehicle-probe scan PORT [--gateway]") }
        confirmTransmit()
        bus = SLCANTransport(path: port)
    }
    do { try await bus.open(bitrate: 500_000, listenOnly: false) } catch { fail("\(error)") }
    let d = Discovery(transport: bus)
    var addresses = Discovery.toyotaPhysicalAddresses
    if command == "demo" || args.contains("--gateway") { addresses += Discovery.toyotaGatewayAddresses }
    print("Asking \(addresses.count) addresses for identification…")
    let found = await d.scan(addresses) { i, n in
        if i % 32 == 0 || i == n { FileHandle.standardError.write(Data("\r  \(i)/\(n)".utf8)) }
    }
    FileHandle.standardError.write(Data("\n".utf8))
    show(found)
    var cap = VehicleCapture(); cap.responders = found
    if command == "demo", let vgrs = found.first(where: { $0.address == .toyota(0x7A1) }) {
        print("Reading \(vgrs.address)…")
        let r = await d.read(vgrs.address, localIDs: 0x01...0x08)
        print("  identification: \(r.identification ?? "—")\n  trouble codes: \(r.troubleCodes ?? "—")")
        for (k, v) in r.localIdentifiers.sorted(by: { $0.key < $1.key }) { print("  21 \(k): \(v)") }
        cap.reads = [r]
    }
    cap.frames = d.loggedFrames
    await bus.close()
    if command == "scan" { save(cap, "scan") } else { print("(demo: nothing saved)") }

case "read":
    guard args.count >= 2, let id = UInt32(args[1], radix: 16) else { fail("usage: vehicle-probe read PORT ID(hex) [SUB(hex)]") }
    let addr: ECUAddress = args.count > 2 ? .toyotaGateway(UInt8(args[2], radix: 16) ?? 0) : .toyota(id)
    confirmTransmit()
    let bus = SLCANTransport(path: args[0])
    do { try await bus.open(bitrate: 500_000, listenOnly: false) } catch { fail("\(error)") }
    let d = Discovery(transport: bus)
    let r = await d.read(addr) { FileHandle.standardError.write(Data("\r  \($0)        ".utf8)) }
    FileHandle.standardError.write(Data("\n".utf8))
    await bus.close()
    print("\(addr)\n  identification: \(r.identification ?? "—")\n  trouble codes: \(r.troubleCodes ?? "—")")
    for n in r.notes { print("  note: \(n)") }
    for (k, v) in r.localIdentifiers.sorted(by: { $0.key < $1.key }) { print("  21 \(k): \(v)") }
    var cap = VehicleCapture(); cap.reads = [r]; cap.frames = d.loggedFrames
    save(cap, "read \(addr)")

default:
    fail("unknown command \(command)")
}
