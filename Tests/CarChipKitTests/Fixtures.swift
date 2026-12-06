// Fixtures copied deliberately from Captures/2026-11-26_*.txt: real USB input reports
// from a CarChip Pro 8226 (serial N-0120-C). The unit had no trips, so these contain
// no location or driving data.

import CarChipKit

func hex(_ s: String) -> [UInt8] {
    s.split(separator: " ").map { UInt8($0, radix: 16)! }
}

enum Fixtures {
    // Requests as sent by carchip-probe.
    static let requestSerialAndTime = hex("55 02 00 98")
    static let requestIdentity = hex("55 15 00 d5")
    static let requestMemory = hex("55 18 00 ee")
    static let requestLog = hex("55 03 00 d4")
    static let requestArea0 = hex("55 06 01 00 72")
    static let requestArea2 = hex("55 06 01 02 48")
    static let requestConfiguration = hex("55 01 00 4c")

    static func report(_ s: String) -> [UInt8] {
        var r = hex(s)
        r += [UInt8](repeating: 0, count: max(0, 32 - r.count))
        return r
    }

    static let replySerialAndTime = report("55 0e 0d 4e 01 20 43 67 05 45 54 14 22 01 03 23 33")
    static let replyIdentity = report("55 0e 10 4e 01 20 43 1e 04 03 00 04 03 15 04 00 82 26 20 84")
    static let replyMemory = report("55 0e 06 08 01 f0 07 02 00 84")
    static let replyArea0 = report("55 10 00 b4")
    static let replyArea2 = report("55 0e 00 ef")
    static let replyConfiguration = report("55 0e 19 08 00 03 15 04 04 00 23 41 55 ef f5 00 09 12 0d 0c 11 05 0f 20 01 01 08 08 02")

    static let logReports: [[UInt8]] = [
        "55 0e 1b 35 43 a0 00 00 00 35 43 a2 05 00 00 13 70 00 00 1a 60 00 00 02 03 12 14 01 02 23 8a 00",
        "55 0e 13 13 70 00 00 1a 60 00 00 05 03 00 15 01 03 23 13 70 00 00 db 00 00 00 00 00 00 00 00 00",
        "55 0e 1b 35 43 a0 00 00 00 35 43 a2 05 00 00 1a 10 00 00 04 10 22 15 01 03 23 13 25 00 00 9d 00",
        "55 0e 13 32 70 00 35 43 a0 00 00 00 35 43 a2 05 00 00 13 70 00 00 4b 00 00 00 00 00 00 00 00 00",
        "55 0e 1a 1a 60 00 00 06 10 10 16 01 04 23 13 70 00 00 1a 60 00 00 09 10 22 16 01 04 23 38 00 00",
        "55 0e 13 13 70 00 00 1a 60 00 00 11 10 10 17 01 05 23 13 70 00 00 07 00 00 00 00 00 00 00 00 00",
        "55 0e 1a 1a 60 00 00 14 10 22 17 01 05 23 13 70 00 00 1a 60 00 00 17 10 10 18 01 06 23 db 00 00",
        "55 0e 13 13 70 00 00 1a 60 00 00 19 10 22 18 01 06 23 13 70 00 00 c4 00 00 00 00 00 00 00 00 00",
        "55 0e 1a 1a 60 00 00 22 10 10 19 01 07 23 13 70 00 00 1a 60 00 00 24 10 22 19 01 07 23 d6 00 00",
        "55 0e 13 13 70 00 00 1a 60 00 00 27 10 10 20 01 01 23 13 70 00 00 e7 00 00 00 00 00 00 00 00 00",
        "55 0e 1a 1a 60 00 00 30 10 22 20 01 01 23 13 70 00 00 1a 60 00 00 33 10 10 21 01 02 23 f6 00 00",
        "55 0e 13 13 70 00 00 1a 60 00 00 35 10 22 21 01 02 23 13 70 00 00 20 00 00 00 00 00 00 00 00 00",
        "55 0e 1b 35 43 a0 00 00 00 35 43 a2 05 00 00 1a 10 00 00 45 54 14 22 01 03 23 13 25 00 00 27 00",
        "55 0e 17 32 70 00 35 43 a0 00 00 00 35 43 a2 05 00 00 13 70 40 07 33 10 00 00 4f 00 00 00 00 00",
        "55 0e 00 ef 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00",
    ].map(hex)

    /// The assembled log buffer (frame payloads joined).
    static var logBuffer: [UInt8] {
        logReports.flatMap { r -> [UInt8] in Array(r[3..<(3 + Int(r[2]))]) }
    }

    /// A fake device answering exactly like the real one did.
    static func replayLink() -> ReplayLink {
        ReplayLink(script: [
            requestSerialAndTime: [replySerialAndTime],
            requestIdentity: [replyIdentity],
            requestMemory: [replyMemory],
            requestLog: logReports,
            requestArea0: [replyArea0],
            requestArea2: [replyArea2],
            requestConfiguration: [replyConfiguration],
        ])
    }
}

