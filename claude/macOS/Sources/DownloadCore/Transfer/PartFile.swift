import Foundation

/// The unfinished file. Every segment is written at its own offset.
final class PartFile: Sendable {
    private let descriptor: Int32
    private let url: URL

    init(_ url: URL) throws {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        self.url = url
        descriptor = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else { throw Self.failure(errno, needed: 0, url) }
    }

    deinit { close(descriptor) }

    /// Makes the file this long. New space is empty and takes no room on the disk until it is written.
    func setLength(_ length: Int64) throws {
        guard ftruncate(descriptor, off_t(length)) == 0 else { throw Self.failure(errno, needed: length, url) }
    }

    func write(_ data: Data, at offset: Int64) throws {
        try data.withUnsafeBytes { bytes in
            var written = 0
            while written < bytes.count {
                let count = pwrite(descriptor, bytes.baseAddress! + written, bytes.count - written, off_t(offset) + off_t(written))
                if count > 0 {
                    written += count
                } else if count == 0 || errno != EINTR {
                    throw Self.failure(errno, needed: Int64(bytes.count - written), url)
                }
            }
        }
    }

    /// Waits until everything written so far reaches the disk before anything that is written later. Without this, a list of
    /// what the file holds could survive a power loss that the file itself does not.
    func sync() throws {
        #if canImport(Darwin)
        // Much faster than a full flush, but not every disk can do it.
        if fcntl(descriptor, F_BARRIERFSYNC) != -1 { return }
        #endif
        guard fsync(descriptor) == 0 else { throw Self.failure(errno, needed: 0, url) }
    }

    static func length(of url: URL) -> Int64? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? NSNumber)?.int64Value
    }

    static func freeSpace(at folder: URL) -> Int64? {
        #if canImport(Darwin)
        // Counts space macOS frees when it is needed. Zero on disks that do not support this.
        if let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let space = values.volumeAvailableCapacityForImportantUsage, space > 0 { return space }
        #endif
        let attributes = try? FileManager.default.attributesOfFileSystem(forPath: folder.path)
        return (attributes?[.systemFreeSize] as? NSNumber)?.int64Value
    }

    static func failure(_ code: Int32, needed: Int64, _ url: URL) -> DownloadFailure {
        switch code {
        case ENOSPC, EDQUOT: .diskFull(needed: needed, available: freeSpace(at: url.deletingLastPathComponent()) ?? 0)
        default: .cannotWrite(String(cString: strerror(code)))
        }
    }
}
