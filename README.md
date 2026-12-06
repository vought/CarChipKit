# CarChipKit

A Swift package, Mac app and command-line tool for the **Davis CarChip**, an OBD-II trip
logger. It reads a CarChip over USB on macOS, downloads and decodes its trips, and reads and
changes its settings. It also includes read-only tools for talking to a car's own computers
over CAN.

Tested with one unit: a CarChip Pro 8226, firmware 3.21.4, USB ID `1b87:0001`, on macOS.

## What's here

| Part | What it is |
|---|---|
| `Sources/CarChipKit` | The core library, pure Swift: USB-serial framing and checksum, commands, log record parsing, trips, configuration, clock correction, the raw download format (`.carchip.json`), and the trip catalog that merges every download. No platform frameworks. |
| `Sources/CarChipHID` | The macOS IOKit HID link. Handles both known USB IDs (`1b87:0001` and the older Cypress `04b4:5500`). |
| `Sources/carchip` | The command-line tool. |
| `Sources/CarChipUI`, `Sources/CarChipApp` | The SwiftUI app: device status, downloads, trips with speed, RPM, load and temperature charts, speed bands, and settings. |
| `Apps/iOS` | An iPhone/iPad build of the same screens. iOS can't reach the CarChip over USB, so it shows trips from downloads made on a Mac. |
| `Sources/VehicleKit`, `Sources/VehicleSerial`, `Sources/vehicle-probe`, `Packs/` | Read-only CAN diagnostics through an SLCAN adapter. See [Docs/VEHICLE.md](Docs/VEHICLE.md). |
| `Tools/` | `carchip-probe` and `carchip-dump` (read-only research tools), Python helpers used while decoding the log, and `make-app.sh`. |
| `Docs/PROTOCOL.md` | The CarChip's USB protocol and log format, with what has been verified on hardware. |
| Root-level `Phase1_*` files, `CarChip Reader/`, `Sources/CarChipLegacy` | The repository's first HID experiment, kept unchanged. |

## How it got here

1. **A first experiment** (the repository's initial commit) tried to reach the CarChip on macOS over HID and serial, without knowing its protocol.
2. **The Davis SDK.** The official SDK download is gone. An older one, CarChip SDK 1.0.6 for 32-bit Windows, was found and run in a Windows 2000 virtual machine with the CarChip passed through over USB. Its `CarChip.dll` only looks for the older USB ID, so a copy patched to this unit's ID was used to get a first connection.
3. **Protocol from the device.** The SDK was disassembled for hints only; everything was then confirmed by talking to the CarChip directly from macOS: a USB HID-to-serial bridge at 9600 baud, frames of `55 cmd len data crc` with CRC-8/SAE-J1850, and the read commands for clock, identity, memory, settings and configuration.
4. **Logs and trips.** The log download and record format were decoded against real drives: speed once per second, selected OBD-II values at set intervals, and power-up, wake-up and trip-start records that mark trips. Speed sampling pauses while the CarChip queries the car, so distance is estimated by solving that gap per trip; on a known route the estimate matched the real distance.
5. **Settings.** Setting the clock, turning VIN recording on, and writing the configuration (speed bands, braking and acceleration thresholds, recorded parameters and intervals) were verified on the unit, each with a read-back.
6. **Apps.** The command-line tool came first, then the Mac app and the iOS viewer, which share the same screens and keep every trip from every saved download.
7. **Clearing the log.** A guarded clear was added: it always makes a fresh download, saves it, reads it back and checks it before the CarChip's memory can be erased. It has been tested against a simulated CarChip only; it has not been run on the real unit.
8. **CAN tools.** `VehicleKit` and `vehicle-probe` were added for reading other modules in the car. They have been tested against a simulated bus only.

## Using it

Requires macOS 14 and Swift 6.

```bash
swift build
swift test
swift run carchip devices            # list attached CarChips
swift run carchip info               # serial, model, clock, memory
swift run carchip download --dir ~/CarChip
swift run carchip decode FILE.carchip.json
swift run CarChipApp                 # the Mac app
Tools/make-app.sh                    # build CarChip.app and install it in /Applications
```

Other commands: `settings`, `set-clock`, `vin-mode on|off`, `set-slot`, `clear-logs`.
Commands that change the CarChip show what they will do and ask for confirmation first.
Downloading adds a small "download" record to the CarChip's own log, as Davis's software does.

## Not included

The Davis SDK, firmware dumps and device captures are not part of this repository.
