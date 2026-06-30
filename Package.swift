// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "DrawbridgeCore",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "DrawbridgeCore", targets: ["DrawbridgeCore"]),
    ],
    targets: [
        .target(name: "DrawbridgeCore"),
        .testTarget(name: "DrawbridgeCoreTests", dependencies: ["DrawbridgeCore"]),
    ]
)
