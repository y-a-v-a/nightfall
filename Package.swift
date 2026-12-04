// swift-tools-version: 6.0
import PackageDescription

let swift5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "Nightfall",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "Nightfall", targets: ["Nightfall"]),
        .executable(name: "StahlHouse", targets: ["StahlHouse"]),
    ],
    targets: [
        // Shaders are shipped as text and compiled at runtime by ShaderLibrary.
        .target(
            name: "Nightfall",
            resources: [.copy("Shaders")],
            swiftSettings: swift5
        ),
        .executableTarget(
            name: "StahlHouse",
            dependencies: ["Nightfall"],
            swiftSettings: swift5
        ),
        .testTarget(
            name: "NightfallTests",
            dependencies: ["Nightfall"],
            swiftSettings: swift5
        ),
        // Tests for the demo's content generators (terrain, house, city).
        .testTarget(
            name: "StahlHouseTests",
            dependencies: ["StahlHouse", "Nightfall"],
            swiftSettings: swift5
        ),
    ]
)
