// swift-tools-version: 6.0
import PackageDescription

let swift5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "Nightfall",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "Nightfall", targets: ["Nightfall"]),
        .executable(name: "StahlHouse", targets: ["StahlHouse"]),
        .executable(name: "Tranquility", targets: ["Tranquility"]),
        .executable(name: "Guggenheim", targets: ["Guggenheim"]),
    ],
    targets: [
        // Shaders are shipped as text and compiled at runtime by ShaderLibrary.
        .target(
            name: "Nightfall",
            resources: [.copy("Shaders")],
            swiftSettings: swift5
        ),
        // The demo apps' shared shell (window, headless stills, benchmark, video,
        // stability) and content helpers. Its API is `package`, not public: it is
        // for the executables in this package only.
        .target(
            name: "DemoKit",
            dependencies: ["Nightfall"],
            swiftSettings: swift5
        ),
        .executableTarget(
            name: "StahlHouse",
            dependencies: ["DemoKit", "Nightfall"],
            swiftSettings: swift5
        ),
        // The second demo: the Apollo 11 landing site on the Moon.
        .executableTarget(
            name: "Tranquility",
            dependencies: ["DemoKit", "Nightfall"],
            swiftSettings: swift5
        ),
        // The third demo: the Guggenheim rotunda at night, lit by fluorescent tubes.
        .executableTarget(
            name: "Guggenheim",
            dependencies: ["DemoKit", "Nightfall"],
            swiftSettings: swift5
        ),
        .testTarget(
            name: "NightfallTests",
            dependencies: ["Nightfall"],
            swiftSettings: swift5
        ),
        // Tests for the shell (flythrough path, flicker measurement).
        .testTarget(
            name: "DemoKitTests",
            dependencies: ["DemoKit", "Nightfall"],
            swiftSettings: swift5
        ),
        // Tests for the demo's content generators (terrain, house, city).
        .testTarget(
            name: "StahlHouseTests",
            dependencies: ["StahlHouse", "DemoKit", "Nightfall"],
            swiftSettings: swift5
        ),
        .testTarget(
            name: "TranquilityTests",
            dependencies: ["Tranquility", "DemoKit", "Nightfall"],
            swiftSettings: swift5
        ),
        .testTarget(
            name: "GuggenheimTests",
            dependencies: ["Guggenheim", "DemoKit", "Nightfall"],
            swiftSettings: swift5
        ),
    ]
)
