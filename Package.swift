// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Drawbridge",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "DrawbridgeCore", targets: ["DrawbridgeCore"]),
        .executable(name: "drawbridge-daemon", targets: ["DrawbridgeDaemon"]),
    ],
    targets: [
        .target(name: "DrawbridgeCore"),
        .testTarget(name: "DrawbridgeCoreTests", dependencies: ["DrawbridgeCore"]),
        .target(name: "CPFShim"),
        .executableTarget(
            name: "DrawbridgeDaemon",
            dependencies: ["DrawbridgeCore", "CPFShim"]
        ),
        .testTarget(name: "DrawbridgeDaemonTests", dependencies: ["DrawbridgeDaemon"]),
    ]
)
