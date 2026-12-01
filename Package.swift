// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Maser",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "Maser", targets: ["Maser"]),
        .executable(name: "maser-trace", targets: ["maser-trace"]),
    ],
    dependencies: [
        .package(url: "https://github.com/dduan/TOMLDecoder", from: "0.4.5"),
        // Blueprint, the native canvas for the agent's `blueprint` diagrams; pinned exactly while it's young.
        .package(url: "https://github.com/bmannakee/flexible-native-canvas", exact: "1.3.1"),
    ],
    targets: [
        .target(
            name: "MaserCore",
            dependencies: [
                .product(name: "TOMLDecoder", package: "TOMLDecoder"),
                .product(name: "BlueprintCore", package: "flexible-native-canvas"),
            ]
        ),
        .executableTarget(
            name: "Maser",
            dependencies: [
                "MaserCore",
                .product(name: "BlueprintCore", package: "flexible-native-canvas"),
                .product(name: "BlueprintRenderer", package: "flexible-native-canvas"),
            ]
        ),
        .testTarget(
            name: "MaserCoreTests",
            dependencies: ["MaserCore", .product(name: "BlueprintCore", package: "flexible-native-canvas")]
        ),
        // Traceability checking for docs/design/; a development tool, not part of the app.
        .target(name: "Traceability"),
        .executableTarget(
            name: "maser-trace",
            dependencies: ["Traceability"]
        ),
        .testTarget(
            name: "TraceabilityTests",
            dependencies: ["Traceability"]
        ),
        // A stand-in for gh that replays recorded responses, for scripts/check-ui; not part of the app.
        .executableTarget(name: "fake-gh"),
        .executableTarget(name: "maser-agent-tools", dependencies: ["MaserCore"]),
        .executableTarget(name: "fake-claude"),
    ]
)
