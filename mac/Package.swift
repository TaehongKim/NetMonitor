// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "NetMonitor",
    defaultLocalization: "en",
    platforms: [.macOS("15.0")],
    products: [
        .library(name: "NetMonitorCore", targets: ["NetMonitorCore"]),
        .executable(name: "NetMonitorApp", targets: ["NetMonitorApp"]),
        .executable(name: "nmroute", targets: ["nmroute"]),
        .executable(name: "NetMonitorHelper", targets: ["NetMonitorHelper"]),
    ],
    targets: [
        .target(name: "NetMonitorCore"),
        .executableTarget(name: "NetMonitorApp", dependencies: ["NetMonitorCore"], resources: [.process("Resources")]),
        .executableTarget(name: "nmroute", dependencies: ["NetMonitorCore"]),
        .executableTarget(name: "NetMonitorHelper", dependencies: ["NetMonitorCore"]),
        .testTarget(name: "NetMonitorCoreTests", dependencies: ["NetMonitorCore"]),
    ]
)
