// swift-tools-version: 6.4
import PackageDescription

// The core and the browser helper also build on Linux, so most tests can run there.
// The app itself needs macOS 27.
var products: [Product] = [
    .library(name: "DownloadCore", targets: ["DownloadCore"]),
    .executable(name: "NativeMessagingHost", targets: ["NativeMessagingHost"]),
]
var targets: [Target] = [
    .target(name: "DownloadCore"),
    .executableTarget(name: "NativeMessagingHost", dependencies: ["DownloadCore"]),
    .testTarget(name: "DownloadCoreTests", dependencies: ["DownloadCore"]),
]

#if os(macOS)
products.append(.executable(name: "MacDownloadManager", targets: ["MacDownloadManager"]))
targets += [
    .executableTarget(name: "MacDownloadManager", dependencies: ["DownloadCore"]),
    .testTarget(name: "MacDownloadManagerTests", dependencies: ["MacDownloadManager", "DownloadCore"]),
]
#endif

let package = Package(
    name: "MacInternetFilesDownloadManager",
    platforms: [.macOS(.v27)],
    products: products,
    targets: targets,
    swiftLanguageModes: [.v6]
)
