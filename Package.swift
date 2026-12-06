// swift-tools-version:6.0
import PackageDescription

// Layout:
//   CarChipKit     pure Swift: protocol, commands, log parsing, models. No IOKit.
//   CarChipHID     macOS IOKit HID bridge link (both USB IDs).
//   CarChipUI      SwiftUI screens shared by the Mac and iOS apps.
//   CarChipApp     proof-of-concept Mac app (swift run CarChipApp).
//   carchip        command-line tool: info, download, decode.
//   VehicleKit     vehicle diagnostics: CAN, ISO-TP, read-only KWP, feature packs.
//   VehicleSerial  SLCAN serial CAN adapters (e.g. CANable) on macOS.
//   vehicle-probe  read-only CAN discovery CLI (Toyota/Lexus first).
//   CarChipLegacy  Phase 1 HID experiment, kept unchanged for the old carchip-test tool.
let package = Package(
    name: "CarChipKit",
    platforms: [
        .macOS(.v14),
        .iOS(.v17),
    ],
    products: [
        .library(name: "CarChipKit", targets: ["CarChipKit"]),
        .library(name: "CarChipHID", targets: ["CarChipHID"]),
        .library(name: "CarChipUI", targets: ["CarChipUI"]),
        .library(name: "VehicleKit", targets: ["VehicleKit"]),
        .executable(name: "vehicle-probe", targets: ["vehicle-probe"]),
        .executable(name: "carchip", targets: ["carchip"]),
        .executable(name: "CarChipApp", targets: ["CarChipApp"]),
        .executable(name: "carchip-test", targets: ["CarChipTests"]),
    ],
    targets: [
        .target(
            name: "CarChipKit",
            path: "Sources/CarChipKit"
        ),
        .target(
            name: "CarChipHID",
            dependencies: ["CarChipKit"],
            path: "Sources/CarChipHID",
            linkerSettings: [.linkedFramework("IOKit")]
        ),
        .target(
            name: "CarChipUI",
            dependencies: ["CarChipKit"],
            path: "Sources/CarChipUI"
        ),
        .executableTarget(
            name: "CarChipApp",
            dependencies: ["CarChipKit", "CarChipHID", "CarChipUI"],
            path: "Sources/CarChipApp"
        ),
        .executableTarget(
            name: "carchip",
            dependencies: ["CarChipKit", "CarChipHID"],
            path: "Sources/carchip"
        ),
        .target(
            name: "VehicleKit",
            path: "Sources/VehicleKit"
        ),
        .target(
            name: "VehicleSerial",
            dependencies: ["VehicleKit"],
            path: "Sources/VehicleSerial"
        ),
        .executableTarget(
            name: "vehicle-probe",
            dependencies: ["VehicleKit", "VehicleSerial"],
            path: "Sources/vehicle-probe"
        ),
        .testTarget(
            name: "VehicleKitTests",
            dependencies: ["VehicleKit"],
            path: "Tests/VehicleKitTests"
        ),
        .testTarget(
            name: "CarChipKitTests",
            dependencies: ["CarChipKit"],
            path: "Tests/CarChipKitTests"
        ),

        // Phase 1 code, kept unchanged.
        .target(
            name: "CarChipLegacy",
            path: "Sources/CarChipLegacy",
            exclude: [],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.linkedFramework("IOKit")]
        ),
        .executableTarget(
            name: "CarChipTests",
            dependencies: ["CarChipLegacy"],
            path: "Tests/CarChipTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
