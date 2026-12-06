# CarChip USB Protocol Notes

Worked out on 2026-11-26 by disassembling Davis CarChip SDK 1.0.6 (`CarChip.dll` 1.7, `DavisHid.dll` 1.0.0.4) and confirmed against a real unit from macOS.

Status: framing, checksum, all read commands in §5, the log format, and the clock, VIN-mode and configuration writes are verified on a CarChip Pro 8226 (firmware 3.21.4). Anything marked *(from DLL, untested)* comes only from reading the SDK code.

---

## 1. USB device

| Property | Value |
|---|---|
| Vendor / Product ID | `0x1b87` / `0x0001` ("Davis Instruments" / "Davis Automotive Device") |
| Speed | Full speed |
| Class | HID, vendor usage page `0xFFA0`, usage `0x01` |
| Input report | 32 bytes, no report ID |
| Output report | 32 bytes, no report ID |
| Feature report | 5 bytes, no report ID |

Report descriptor:

```
06 a0 ff 09 01 a1 01 09 01 15 00 26 ff 00 75 08 95 20 81 02
09 02 75 08 95 20 91 02 09 03 75 08 95 05 b1 02 c0
```

This is the same layout as Cypress's USB-to-serial HID bridge. Older USB CarChips use the Cypress ID `04b4:5500`, and SDK 1.0.6 only looks for that ID. Newer units like this one report Davis's own ID but behave the same way.

## 2. Bridge layer (USB ↔ serial)

The CarChip speaks a serial protocol. The USB HID interface is only a bridge that carries those bytes.

**Setup, once after opening:** send a feature report to set the bridge to 9600 baud, 8 data bits:

```
feature report (5 bytes): 80 25 00 00 03
                          └──┬──────┘ └─ 0x03 = 8 data bits
                             0x00002580 = 9600 baud, little-endian
```

**Sending:** wrap up to 30 bytes of serial data in a 32-byte output report:

```
byte 0     0x20       (constant; DavisHid.dll always sets it)
byte 1     n          (number of data bytes, 1–30)
byte 2..   data[n]
rest       0x00 padding to 32 bytes
```

Longer messages are split across several reports.

**Receiving:** input reports are 32 bytes. The serial bytes start at byte 0 with no header, and each reply frame (up to 27 data bytes) arrives in its own report; long transfers are streams of such frames (§6).

On Windows, `DavisHid.dll` reads and writes 33-byte buffers: report ID `00` plus 32 bytes. On macOS, IOKit uses report ID 0 and the 32-byte payload.

## 3. CarChip frame

```
55  cmd  len  data[len]  crc
```

- `55`: sync byte.
- `cmd`: command code. Replies carry their own code, which differs from the request's (see §5).
- `len`: number of data bytes.
- `crc`: CRC-8/SAE-J1850 over `55 cmd len data…`.

### Checksum: CRC-8/SAE-J1850

Polynomial `0x1D`, initial value `0xFF`, MSB-first, no reflection, final XOR `0xFF`.

```swift
func crc8(_ bytes: [UInt8]) -> UInt8 {
    var c: UInt8 = 0xFF
    for b in bytes {
        c ^= b
        for _ in 0..<8 { c = (c & 0x80) != 0 ? (c << 1) ^ 0x1D : c << 1 }
    }
    return c ^ 0xFF
}
// crc8([0x55, 0x02, 0x00]) == 0x98  (matches the SDK's built-in probe)
```

Checked against the SDK's hard-coded probe (`55 02 00 98`) and a real reply (§5).

### Escaped mode *(from DLL, untested)*

`CarChip.dll` also supports an escaped framing mode. It turns this mode on when, right after opening, the probe `55 02 00 98` gets back the 17 bytes `00 01 02 … 10`. It then sends `55 01` and waits 450 ms. In this mode, frames are wrapped as `55 04 <len-1> …`, and every `0x55` inside the frame is followed by a `0x00` stuffing byte. The unit tested here answered the probe normally, so it uses plain framing.

## 4. How the SDK runs one command

`CarChip.dll`'s transaction routine (at `0x10001cbe`) takes:

```
(requestCmd, requestLen, requestData, expectedReplyCmd, replyBuffer, maxReplyLen, timeoutMs)
```

1. It builds and sends `55 requestCmd requestLen data crc`.
2. It reads the sync byte `55`. Anything else is an error (`-200`).
3. It reads the reply code and requires it to equal `expectedReplyCmd`.
4. It reads the reply length and requires it to be at most `maxReplyLen`.
5. It reads that many data bytes, then the CRC, and checks the CRC.
6. If the transaction fails three times in a row, it reopens the port.

## 5. Commands

**Read-only commands:**

| Request | Payload | Reply code | Reply length | Meaning | Status |
|---|---|---|---|---|---|
| `02` | — | `0e` | 13 | Serial number + current time | **Verified** |
| `15` | — | `0e` | 16 | Identity: serial, versions, product number | **Verified** (fields partly decoded) |
| `18` | — | `0e` | 6 | Memory information | **Verified** |
| `03` | — | `0e` × n | ≤ 33 each | Download log buffer (stream, see §6) | **Verified** |
| `06` | 1 byte area | `0e` × n | ≤ 33 each | Download another log area (`02` = accident log per SDK) | **Verified** (`02` was empty; `00` replied with code `10` and no data) |
| `17` | — | `0e` | 1 | LED mode: 1 = "diagnostic" blink patterns, 0 = disabled | **Verified** (unit: 1) |
| `1f` | — | `0e` | 1 | Alarm on (alarm models 8225/8245 only) | **Verified** (unit: 0) |
| `21` | — | `0e` | 1 | VIN mode: 1 = read the VIN before each trip | **Verified** (0, then 1 after `22 01`) |
| `1d` | — | `0e` | 1 | Car type: "anomalous vehicle" number, 0 = normal | **Verified** (unit: 0) |
| `20` | — | `0e` | 1 | Trouble byte: 1 = anomalous vehicle detected | **Verified** (unit: 0) |
| `01` | — | `0e` | 25 | Configuration: firmware, status, speed bands, thresholds, sampling slots | **Verified** (see below) |
| `0d` | 7-byte read header | `0e` | ≤ 27 | **Memory read**: `00 <space> 00 00 <addrLo> <addrHi> <len>` | **Verified**, read form only (see below) |

**Commands that change the device. Never send these from tools.**

| Code | SDK function |
|---|---|
| `0a` | SetTime: **verified 2026-11-26, see "`0a`: set clock" below**. Use only via `WriteCommand.setClock` |
| `25` | SetProgressiveTime (same 8-byte payload; purpose of the "progressive" variant unknown) |
| `0b` | ClearLogs, payload `00 0f f0 ff` (fixed, from the SDK), empty `0e` ack; the SDK waits up to 8 s. Sendable only through the guarded clear: `prepareClear` (fresh download, saved, read back and verified) then `clearLogs(after:)` (refuses a verification older than 10 minutes, a different serial number, or new data since the download). **Never sent to the test unit** |
| `13` | ClearAccidentLogs, payload `00 01 02 03` per the SDK, 15 s timeout. Not implemented |
| `08` | ClearTroubleCodes |
| `22` | EnableVinMode, payload 1 byte (1 = on). **Verified 2026-11-26**: `22 01` turned VIN mode on, empty `0e` ack. Use only via `WriteCommand.setVINMode` |
| `16`, `1e`, `1c` | EnableLED / EnableBeep / SetCarType (1-byte payloads per SDK; untested) |
| `09` | **Configuration write** (firmware ≥ 2.18): 18 bytes = EEPROM 03–14, empty ack. Implemented as `CarChipSession.unsafeWriteConfiguration` (see "Writing the configuration"). **Verified 2026-11-26** on the test unit, with read-back |
| `1a`, `24` | Older / "progressive" configuration writes (not decoded) |
| `0d` with first byte `01` | **Memory write** (`01 <space> 00 00 <lo> <hi> <len> <data…>`): the SDK writes EEPROM config this way. Never send |
| raw `55 01`, raw `55 03` | Unframed mode switches the SDK sends; purpose unclear |

### `18`: memory information (verified)

```
← 55 0e 06  08 01  f0 07  02 00  84
            page   total  used    (all little-endian 16-bit)
```

Page size is 264 bytes (`0x0108`), with 2,032 pages in total (536,448 bytes) and 2 pages used (528 bytes). The SDK reports total = pageSize × total and used = pageSize × used.

### `0a`: set clock (verified, writes to the device)

```
→ 55 0a 08  ss mm hh DD MM 00 YY 00  crc     BCD, same layout as the clock in `02`; weekday sent as 0 (as the SDK does)
← 55 0e 00 ef                                empty acknowledgement
```

Observed on 2026-11-26:
- The device clock read back exactly the time sent.
- The seconds-since-power-up counter **restarted from 0**, so the new time becomes the new base.
- The log gained a `Clock set` event (`1a 50 …`) carrying the new time.
- No data was erased.

The CarChip has no time zone; `carchip set-clock` sends the Mac's local wall-clock time. The clock's backup is weak: after years in storage it had stopped and resumed from where it stopped at each power-up, and after being set it drifted about 16 minutes slow over a day with time unplugged. The library records a clock correction at every download.

### `01`: configuration (verified, firmware 3.21)

```
← 55 0e 19  08 00 03 15 04 04 00 | 23 41 55 ef f5 00 09 12 | 0d 0c 11 05 0f | 20 01 01 08 08  02
            ?? ?? firmware 3.21.4   EEPROM 03–0a: thresholds    slot PIDs        interval bytes
                  ?? status(bit0 = clear-CEL armed)
```

- **Speed bands**: 3 bytes, mph (35 / 65 / 85 on this unit).
- **Braking**: extreme = (257 − b) km/h/s, hard = (257 − b) km/h/s (`ef` → 18 → 5.0 m/s²; `f5` → 12 → 3.3 m/s²).
- Byte 5 of the block: unknown (0).
- **Acceleration**: hard = b km/h/s, extreme = b km/h/s (`09` → 2.5 m/s²; `12` → 5.0 m/s²). 1 km/h/s = 0.2778 m/s².
- **Slots 1–5**: OBD-II PIDs directly (`0d` speed, `0c` RPM, `11` throttle, `05` coolant, `0f` intake air).
- **Interval bytes**: low 5 bits × 5 s; bit 5 (`0x20`) = 1-second logging (speed). Matches the drive: RPM every 5 s, coolant every 40 s.
- The trip's `Speed bands` (status 30) and `Selected parameters` (status 31) log records repeat EEPROM 03–0a and 0b–14 byte for byte.
- The SDK uses a different reader for firmware below 2.18; older units may lay this out differently.

### Writing the configuration (verified 2026-11-26)

The SDK's writer for firmware ≥ 2.18 sends two commands, then the SDK's sample reads back:

1. `09` + 18 bytes, the same layout as EEPROM 03–14:
   `mph ×3 | (1 − round(extremeBrake × 3.6)) & ff | (1 − round(hardBrake × 3.6)) & ff | 00 | round(hardAccel × 3.6) | round(extremeAccel × 3.6) | PID ×5 | interval byte ×5`
   (thresholds in m/s²; ×3.6 converts to km/h per second). Reply: empty `0e`.
2. `0d 01 03 00 00 16 00 08` + 8 bytes: the backup copy at EEPROM 16–1d:
   `round(mph × 1.609) ×3 | round(extremeBrake × 10.204) | round(hardBrake × 10.204) | round(hardAccel × 10.204) | round(extremeAccel × 10.204) | NOT(previous byte)`. Reply: empty `0e`.

The library's encoder reproduces the unit's EEPROM 03–14 bytes exactly from the decoded configuration (test `encoderReproducesTheDevicesOwnBytes`). The unit's stored backup copy differs by one unit in some thresholds from what this formula gives (it was written from slightly different values), which the SDK's reader tolerates (±1 mph, ±0.3 m/s²).

**Interval bytes:** the SDK docs say intervals are seconds (5/10/20/30/60), but this unit stores `01` and `08`, and its drives sampled every 5–6 speed samples per unit (see "Trips, timing and gaps"). Because the unit isn't settled, the library only writes interval bytes 1, 2, 4, 6, 12, or leaves the existing value. Slot 1's `20` (1-second speed logging) can't be changed.

Logs are not erased by a configuration change (the SDK's own sample writes, reads and restores the configuration in its self-test).

### `0d`: memory access (verified, read form only)

```
read : 55 0d 07  00 <space> 00 00 <addrLo> <addrHi> <len>    → 55 0e <len> <bytes>
write: 55 0d 0f  01 <space> 00 00 <addrLo> <addrHi> <len> <data…>   (SDK config writer; NOT sent)
```

Header bytes 2–3 are ignored: every space is 64 KB. Unsupported spaces answer with reply code **`11`**, echoing the request. Spaces probed on 2026-11-26, read-only:

| Space | Contents |
|---|---|
| `00` | Log memory (DataFlash): event records |
| `01` | **Program flash**: ARM7 code. `0000`–`7410` bootloader, `7fe0`–`7fff` factory identity block, `8000`–`ffff` main firmware (continues to the end; may be truncated by the 64 KB limit) |
| `02`, `06`–`0a`, `10`, `11`, `81` | not supported (reply `11`) |
| `03` | **Configuration EEPROM** (map below) |
| `04` | RAM (contains page count `07f0` and other live variables) |
| `05` | Real-time clock: 7 BCD bytes, same layout as the `02` clock (read 2026-11-26 12:10:09) |

**EEPROM (space 03) map:**

| Address | Bytes | Meaning |
|---|---|---|
| `00`–`02` | `05 00 00` | unknown, possibly a settings bitfield (LED / VIN / alarm?) |
| `03`–`0a` | `23 41 55 ef f5 00 09 12` | speed bands + thresholds (as in `01`) |
| `0b`–`14` | `0d 0c 11 05 0f 20 01 01 08 08` | slots + intervals |
| `16`–`1d` | `38 69 89 32 23 19 32 cd` | the same bands in km/h, thresholds in 0.01 g, check byte = NOT previous byte |
| `23`–`28` | `aa fa 00 0a 00 05` | unknown (`aa fa` looks like a validity marker) |
| `29`– | `00` | unused |

**Factory identity block (space 01, `7fe0`):** `"07315.062B01"`, then `1e 04 | 4e 01 20 43 | 03 00 04 00 | 82 26 20`: hardware bytes, serial (N-0120-C), bootware version, product number (8226). The `15` identity reply comes from here.

The firmware can be dumped with `Tools/carchip-dump` (read-only). Dumps are Davis's code and are not included in this repository.

### `15`: identity (verified, partly decoded)

```
← 55 0e 10  4e 01 20 43  1e 04 03 00 04 03 15 04  00 82 26 20  84
            serial       8 version/hardware bytes  product no.
```

- Bytes 0–3: serial number, decoded as in `02`.
- Bytes 12–14: product number as BCD, `00 82 26` = **8226 (CarChip Pro)**. Byte 15 (`20`) is a suffix character, ignored when it's `ff`.
- Bytes 4–11: firmware version, bootware version and hardware version, each byte returned separately. The mapping of each byte to each field hasn't been confirmed yet.

### `02`: serial number and time (verified)

Exchange from 2026-11-26:

```
→ 55 02 00 98
← 55 0e 0d  4e 01 20 43  67 05  45 54 14 22 01 03 23  33
            └─ serial ─┘ └ofs┘ └──── BCD clock ─────┘ └crc
```

**Serial number** (4 bytes), formatted by `CarChipConvertSerialNumberToString`:

```
char(b0) "-" hex(b1) hex(b2) "-" char(b3)
4e 01 20 43  →  "N-0120-C"
```

**Seconds since power-up** (2 bytes, little-endian): `0x0567` = 1383. The SDK adds this to the clock value. When first found, the clock had stopped at 2023-01-22 and resumed from there at each power-up (its backup had run flat). After being set, it kept time across ~6 hours unplugged, so it has a small backup that drains over long storage. So the device's current time is clock + this counter, and it can be years behind real time. The `Timestamp` log record carries the same counter. 1383 here and 1856 eight real minutes later confirm it's in seconds.

**Clock** (7 bytes, BCD), decoded by the SDK routine at `0x10001088`:

| Byte | Field | Mask | Example |
|---|---|---|---|
| 0 | seconds | `0x7F` | `45` |
| 1 | minutes | `0x7F` | `54` |
| 2 | hours | `0x3F` | `14` |
| 3 | day | `0x3F` | `22` |
| 4 | month | `0x1F` | `01` |
| 5 | (weekday, ignored) | | `03` |
| 6 | year − 2000 | | `23` |

Example: 2023-01-22 14:54:45, before the offset is applied.

## 6. Log download and record format

### Transfer (verified)

After `03`, or `06 <area>`, the device sends a stream of `0e` frames, one frame per USB input report, each with up to 27 data bytes. **A zero-length frame (`55 0e 00 ef`) ends the stream.** Concatenate the data bytes of all frames, in order, to get the log buffer. Every frame has its own CRC. The SDK retries a frame up to 3 times on error.

On 2026-11-26 the unit returned 14 frames plus the terminator: 322 bytes in 0.03 s (`Tests/CarChipKitTests/Fixtures.swift`).

**Downloading isn't completely read-only: each `03` download appends a `Timestamp` event and a `Download` status record (8 bytes)** to the log. Power-up and USB-connect records are also added each time the unit is plugged in. Confirmed on 2026-11-26: the log grew from 322 to 330 bytes between two downloads.

### Record format (verified against real data)

The buffer is a sequence of variable-length records:

```
header  data[header & 0x0F]
        └ high nibble = record kind, low nibble = number of data bytes
```

Kinds seen so far, with names from the SDK's own debug labels:

| Header | Kind | First data byte | Notes |
|---|---|---|---|
| `1x` | **Event** | event code (table below) | `x = 3`: code + 2 bytes. `x = 10`: code + 2 bytes + 7-byte BCD clock (§5 format) |
| `3x` | **Status** | status code (table below) | |
| `b2`, `b3` | **OBD-II sample** | PID | Remaining 1–2 bytes are the raw OBD value; **2-byte values are little-endian** |
| `c1` | **Speed sample** | km/h | One per second while driving |
| `fx` | Filler, length treated as 0 | | |

The SDK's validator accepts only `13`, `1a`, `30`–`3f`, `b2`–`b3` and `c1` as headers, and marks anything else as corrupt.

**Event codes** (`1x` records):

| Code | Meaning | Code | Meaning |
|---|---|---|---|
| `10` | Power up | `30` | Trip start |
| `11` | Brownout | `40` | Trip end |
| `12` | Power down | `50` | Clock set |
| `13` | Wake up | `60` | Clock rollover (written every 12 h while powered) |
| `19` | Vehicle bus: CAN | `70` | Timestamp (2 bytes = seconds since power-up) |
| `20`–`23` | Vehicle bus: PWM / VPW / ISO / KWP | `80` | DTC overflow |
| `24` | Link: RS232 | `81` | DTC cleared |
| `25` | Link: USB | `90` | Configuration altered |
| `e0`–`ef` | Error 0–11 | | |

**Status codes** (`3x` records):

| Code | Meaning | Code | Meaning |
|---|---|---|---|
| `10` | Download | `40`, `41` | VIN |
| `20` | Clear | `42` | OBD readiness code |
| `30` | Speed bands | `43` | Status 1 |
| `31` | Selected parameters | `60` | Power down (old style) |
| `32` | EEPROM init | `70` | Status |
| `33` | Protocol | `80` | Version |
| `34` | Max speed | `90` | Braking: extreme |
| `91` | Braking: hard | `92` | Cruise |
| `93`, `94` | Acceleration: hard / extreme | `95` | Event marker (followed by `35` Event speed) |
| `b0`–`b2` | DTC record / freeze-frame code / data | `e1`, `e2`, `e9` | Mode 1 / 2 / 9 supported-parameter bitmaps |
| `35` | Event speed | `91`… | Braking: hard, cruise, acceleration: hard/extreme, event marker, … |

### A trip (verified on a real drive, 2026-11-26)

A 6-minute drive in one power cycle looked like this (`Tests/CarChipKitTests/DriveFixture.swift` is a synthetic log with the same structure):

```
1a 10 …  Power up @ device time
13 12 dd 00  Power down, value = seconds the PREVIOUS power cycle lasted (written at the next power-up)
35 e2 / e4 / e3 / e1 …   supported-parameter bitmaps (e1 = Mode 1 PIDs)
39 30 …  Speed bands (8 bytes, not decoded)
3b 31 0d 0c 11 05 0f 20 01 01 08 08   Selected parameters: PIDs 0D 0C 11 05 0F + 5 interval bytes (not decoded)
34 80 03 15 04   Version
34 42 07 6d 00   OBD readiness code
c1 … ×217 interleaved with b3 0c … (RPM) and b2 11/05/0f … (throttle, coolant, intake air)
31 95, 32 35 17  Event marker, Event speed 23 km/h: logged 2 s after speed jumped 23 → 33 km/h in one second
                 (≈ 0.28 g, the default hard-acceleration threshold), so most likely a hard-acceleration event
32 34 32         Max speed 50 km/h
13 40 75 01      Trip end, value = 373 s since power-up
13 e6 75 01      Error 6, value 373 (meaning unknown)
```

There is **no Trip start record**; a trip is the power cycle containing samples.

**Sampling rate:** speed is logged once per second. That's the only rate that fits: 217 samples within a 373-second power cycle, and an integrated distance of 1.2 mi at up to 31 mph. RPM and throttle were logged about every 5 s, and coolant and intake-air temperature about every 30 s, each at the position in the stream where it was taken. So the number of `c1` samples before an OBD record gives its time to about 1 s.

**OBD values** use the standard SAE J1979 formulas: RPM = value ÷ 4 (little-endian 16-bit), temperature = A − 40 °C, throttle = A × 100 ÷ 255 %. The drive's coolant temperature went from 10 °C to 56 °C and intake air read 8–12 °C, consistent with a cold-start morning drive.

### Trips, timing and gaps (verified on 4 trips, 2026-11-26)

- **A trip begins at** a Power up (`1a 10`), a Wake up (`1a 13`, value = seconds since the power-up whose clock reading it carries), or a **Trip start** (`1a 30`, value = bus protocol, 6 = CAN 11-bit 500 kbit/s). The CarChip can stay powered between engine runs, so several trips can share one power cycle; the device clock kept running while unplugged for ~6 hours, so it does have some backup (it had run flat after years unused).
- **Trip end** (`13 40`) value = seconds since the trip began (trip start if logged, else wake-up or power-up). It matched the next power-up within ~20 s every time.
- Setup records repeat per trip: bus (`1a 19`, value 6), VIN (`3f 40` + `34 41`; once only `3f 40` was logged), status `9a 01` (bus type), `33 04` (protocol), supported-PID bitmaps `e1`–`e9`, speed bands `30`, selected parameters `31`, version `80`, readiness `42`.
- **Speed sampling pauses during OBD queries.** Speed is logged every second, but each OBD parameter query stops it; with four parameters every 5 s, the queries took ~3.6 s each on a 2008 LX570 (~1.5 s on the first drive). The interval setting counts speed-sample cycles: interval byte 1 = one query round per 5 speed samples (the log shows exactly 5–6 samples between rounds). So more or faster-polled parameters mean longer speed gaps. Duration ≈ speed samples × 1 s + OBD records × gap; the library solves the gap per trip and interpolates speed across it. **Validated 2026-11-26:** on a longer drive the estimate (22.8 mi, against 5.7 mi without the gap model) matched the known route distance.
- Temperatures read raw `0` (−40 °C) with the engine off; treated as no reading.
- New status codes seen: `91` braking hard (with `35` event speed), `95` event marker, `9a` bus type, `33` protocol, `e6`/`e7`/`e9` more parameter bitmaps.

### VIN (verified 2026-11-26)

With VIN mode on, the VIN is logged before each trip as two status records, ASCII:

```
3f 40 <14 characters>     VIN part 1
34 41 <3 characters>      VIN part 2       → 17-character VIN
```

### Still unknown

- Speed band and selected-parameter interval encodings, the `e2`–`e4` bitmaps, readiness code bytes, and `Error 6`.
- DTC (trouble code) records and accident-log records. None seen yet.

## 7. Record layouts (SDK output, for reference)

The Davis SDK headers (`Structures.h`, `SDK.h`; not included here) and the open-source "CarChip SDK .Net" wrapper describe the records the SDK *produces*: TripRecord, ActivityRecord, AccidentRecord, DiagnosticRecord, ConfigInfo and CarChipVersionInfo. They're a guide to what the wire records must contain, not their byte layout.

## 8. Tools

`Tools/carchip-probe/main.swift` is a small macOS command-line program. It configures the bridge, sends one allow-listed read-only command, records every reply report until the device goes quiet, and can save them with `--out`. It matches both USB IDs (`1b87:0001`, `04b4:5500`). See its header comment for build and usage.
