// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Vela",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .library(name: "VelaCore", targets: ["VelaCore"]),
        .executable(name: "Vela", targets: ["Vela"]),
        .executable(name: "vela-notify", targets: ["VelaNotifyCLI"])
    ],
    targets: [
        .target(
            name: "VelaCore",
            path: "Sources/VelaCore",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .executableTarget(
            name: "Vela",
            dependencies: ["VelaCore"],
            path: "Sources/Vela",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .linkedFramework("Carbon")
            ]
        ),
        .executableTarget(
            name: "VelaNotifyCLI",
            path: "Sources/VelaNotifyCLI",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .executableTarget(
            name: "VelaSelfTest",
            dependencies: ["VelaCore"],
            path: "Sources/VelaSelfTest",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
