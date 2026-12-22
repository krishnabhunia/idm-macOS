import Foundation
import Synchronization
import Testing

/// Linux has a volume in memory. On a Mac a small disk image is opened, which all tests that run at the same time share.
struct SecondVolume {
    let folder: URL

    #if os(macOS)
    private struct Image {
        var file: URL, folder: URL
        /// The disk itself. Its name still works when the volume is gone and only the disk is busy.
        var device: String
        var users = 1
    }
    private static let opened = Mutex<Image?>(nil)

    init() throws {
        folder = try Self.opened.withLock { image in
            if let folder = image?.folder {
                image?.users += 1
                return folder
            }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("volume-\(UUID())")
            let file = folder.appendingPathExtension("sparseimage")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            _ = try #require(try Self.hdiutil(
                ["create", "-size", "100m", "-type", "SPARSE", "-fs", "APFS", "-volname", "Second", file.path]), "create")
            let attached = try #require(try Self.hdiutil(["attach", file.path, "-nobrowse", "-mountpoint", folder.path]), "attach")
            // The first one is the whole disk.
            let device = attached.split(whereSeparator: \.isWhitespace).first { $0.hasPrefix("/dev/disk") }
            image = Image(file: file, folder: folder, device: device.map(String.init) ?? folder.path)
            return folder
        }
    }

    /// The last user closes the image. macOS may still be looking at it for a moment.
    func remove() {
        Self.opened.withLock { image in
            image?.users -= 1
            guard let old = image, old.users == 0 else { return }
            image = nil
            for _ in 1...20 {
                if (try? Self.hdiutil(["detach", old.device, "-force"])) != nil || !FileManager.default.fileExists(atPath: old.device) {
                    for url in [old.folder, old.file] { try? FileManager.default.removeItem(at: url) }
                    return
                }
                Thread.sleep(forTimeInterval: 0.5)
            }
            print("The disk image \(old.file.path) is still open")
        }
    }

    /// What it wrote, or nil when it failed. Through a file, because a helper that keeps running would keep a pipe open.
    private static func hdiutil(_ arguments: [String]) throws -> String? {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("hdiutil-\(UUID()).txt")
        try Data().write(to: output)
        defer { try? FileManager.default.removeItem(at: output) }
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardOutput = handle
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? try String(contentsOf: output, encoding: .utf8) : nil
    }
    #else
    init() throws { folder = URL(fileURLWithPath: "/dev/shm", isDirectory: true) }
    func remove() {}
    #endif
}
