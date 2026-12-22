// swift-tools-version: 5.9
import PackageDescription

var targets: [Target] = [
    .target(name: "TransferKit"),
    .target(name: "IDMCore"),
    .testTarget(name: "IDMCoreTests", dependencies: ["IDMCore"]),
    .testTarget(name: "TransferKitTests", dependencies: ["TransferKit"])
]

#if os(macOS)
targets += [
    .target(name: "IDMBridgeProtocol", path: "Browser/Protocol"),
    .executableTarget(name: "IDMBridge", dependencies: ["IDMBridgeProtocol"]),
    .executableTarget(name: "IDMApp", dependencies: ["IDMCore", "TransferKit", "IDMBridgeProtocol"]),
    .testTarget(name: "IDMAppTests", dependencies: ["IDMApp", "IDMBridgeProtocol", "IDMCore"])
]
#endif

let package = Package(name: "IDM", platforms: [.macOS("27.0")], targets: targets)
