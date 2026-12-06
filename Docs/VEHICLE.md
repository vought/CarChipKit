# Vehicle diagnostics: VehicleKit and vehicle-probe

Read-only tools for talking to a car's own computers over CAN through an SLCAN serial adapter
(for example a CANable). **Status: tested against a simulated Lexus LX570 bus only; not yet run
on a vehicle.**

## What's here

| Part | What it does |
|---|---|
| `Sources/VehicleKit` | CAN frames, ISO-TP (single-frame requests, multi-frame replies with flow control), a **read-only** KWP2000 client, discovery (monitor / scan / read), capture files, feature-pack loading and validation, and a simulated LX570 bus. Pure Swift + Foundation. |
| `Sources/VehicleSerial` | SLCAN serial transport for macOS. |
| `Sources/vehicle-probe` | Command-line tool. |
| `Packs/` | Feature packs: JSON lists of a make's ECU addresses and readable parameters. `obd2-standard.json` (SAE J1979 mode 01 PIDs) and `toyota-lexus.json` (ECU addresses from the OBDb community definitions). |
| `Tests/VehicleKitTests` | Tests against the simulated bus and the packs. |

## Safety rules (enforced in code)

1. **Read-only services only.** `KWPClient` can send identification (1A), read data (21, 22), read trouble codes (13, 17, 18) and tester-present (3E). Clearing codes, sessions, security access, I/O and actuator control, routines, writes, resets and downloads are refused before anything is transmitted.
2. **Listen-only monitoring.** `monitor` opens the adapter in silent mode, which can't transmit or acknowledge, and the transport refuses to send.
3. **Packs are checked on load.** `FeaturePack.validate()` rejects any parameter whose request isn't a read-only service, and any service action that has request steps without being verified.
4. **Confirmation.** Commands that transmit ask you to confirm: vehicle parked, ignition ON, engine OFF.

## Using it

```bash
swift run vehicle-probe demo                    # try everything against the simulated LX570
swift run vehicle-probe ports                   # find the adapter's serial port
swift run vehicle-probe monitor /dev/cu.usbmodem-XXXX 30
swift run vehicle-probe scan /dev/cu.usbmodem-XXXX --gateway
swift run vehicle-probe read /dev/cu.usbmodem-XXXX 7B0         # or: read PORT 750 2A for a gateway module
```

Every real run is saved as JSON in `Captures/vehicle/`, which is git-ignored. Start with
`monitor` (listen-only) to check the wiring before anything that transmits.

## Wiring

CAN is on OBD-II pins 6 (CAN-H) and 14 (CAN-L); ground is pins 4 and 5. The LX570's diagnostic
bus runs at 500 kbit/s with 11-bit IDs (the CarChip logs it as protocol 6).
