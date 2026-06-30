// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Drawbridge",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "DrawbridgeCore", targets: ["DrawbridgeCore"]),
        .library(name: "DrawbridgeIPC", targets: ["DrawbridgeIPC"]),
        .executable(name: "drawbridge-daemon", targets: ["DrawbridgeDaemon"]),
    ],
    targets: [
        .target(name: "DrawbridgeCore"),
        .testTarget(name: "DrawbridgeCoreTests", dependencies: ["DrawbridgeCore"]),
        .target(name: "DrawbridgeIPC"),
        .target(name: "CPFShim"),
        .executableTarget(
            name: "DrawbridgeDaemon",
            dependencies: ["DrawbridgeCore", "DrawbridgeIPC", "CPFShim"]
        ),
        .testTarget(name: "DrawbridgeDaemonTests", dependencies: ["DrawbridgeDaemon"]),
    ]
)
