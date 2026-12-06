// swift-tools-version:5.5
import PackageDescription

let package = Package(
    name: "CarChipKit",
    platforms: [
        .macOS(.v10_15)
    ],
    products: [
        .library(
            name: "CarChipKit",
            targets: ["CarChipKit"]
        ),
        .executable(
            name: "carchip-test",
            targets: ["CarChipTests"]
        ),
    ],
    targets: [
        .target(
            name: "CarChipKit",
            dependencies: [],
            path: "Sources/CarChipKit",
            linkerSettings: [
                .linkedFramework("IOKit")
            ]
        ),
        .executableTarget(
            name: "CarChipTests",
            dependencies: ["CarChipKit"],
            path: "Tests/CarChipTests"
        ),
    ]
)
