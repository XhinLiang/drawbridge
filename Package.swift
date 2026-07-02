// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Drawbridge",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "DrawbridgeCore", targets: ["DrawbridgeCore"]),
        .library(name: "DrawbridgeIPC", targets: ["DrawbridgeIPC"]),
        .executable(name: "drawbridge-daemon", targets: ["DrawbridgeDaemon"]),
        .executable(name: "DrawbridgeApp", targets: ["DrawbridgeApp"]),
    ],
    targets: [
        .target(name: "DrawbridgeCore"),
        .testTarget(name: "DrawbridgeCoreTests", dependencies: ["DrawbridgeCore"]),
        .target(name: "DrawbridgeIPC"),
        .target(name: "CPFShim"),
        .target(name: "CTunShim"),
        .executableTarget(
            name: "DrawbridgeDaemon",
            dependencies: ["DrawbridgeCore", "DrawbridgeIPC", "CPFShim", "CTunShim"]
        ),
        .testTarget(name: "DrawbridgeDaemonTests", dependencies: ["DrawbridgeDaemon"]),
        .executableTarget(
            name: "DrawbridgeApp",
            dependencies: ["DrawbridgeCore", "DrawbridgeIPC"],
            path: "app/Drawbridge",
            exclude: ["Info.plist", "Drawbridge.entitlements"]
        ),
        .testTarget(name: "DrawbridgeAppTests"),
    ]
)
