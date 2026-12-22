import Foundation
import Testing

/// Linux has a volume in memory. On a Mac a small disk image is opened.
struct SecondVolume {
    let folder: URL

    #if os(macOS)
    private let image: URL

    init() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("volume-\(UUID())")
        image = base.appendingPathExtension("sparseimage")
        folder = base
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Self.hdiutil("create", "-size", "100m", "-type", "SPARSE", "-fs", "APFS", "-volname", "Second", image.path)
        try Self.hdiutil("attach", image.path, "-nobrowse", "-mountpoint", folder.path)
    }

    func remove() {
        try? Self.hdiutil("detach", folder.path, "-force")
        for url in [folder, image] { try? FileManager.default.removeItem(at: url) }
    }

    private static func hdiutil(_ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0, "hdiutil \(arguments)")
    }
    #else
    init() throws { folder = URL(fileURLWithPath: "/dev/shm", isDirectory: true) }
    func remove() {}
    #endif
}
