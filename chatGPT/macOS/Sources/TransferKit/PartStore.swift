import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct Plan: Codable, Equatable, Sendable {
    let length: Int64?
    let validator: Validator?
    let count: Int
    private let resource: String

    init(url: URL, length: Int64?, validator: Validator?, connections: Int) {
        self.length = length
        self.validator = validator
        self.resource = Self.identity(url)
        // Small transfers don't benefit from many extra handshakes.
        count = validator == nil ? 1 : min(connections, max(1, Int((length ?? 0) / 524_288)))
    }

    func matches(_ url: URL) -> Bool { resource == Self.identity(url) }

    private static func identity(_ url: URL) -> String {
        #if canImport(CryptoKit)
        // Never store a signed redirect URL in the Mac's partial manifest.
        return Data(SHA256.hash(data: Data(url.absoluteString.utf8))).base64EncodedString()
        #else
        return url.absoluteString
        #endif
    }
}

private func systemError() -> POSIXError {
    POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
}

/// A part is written contiguously from byte zero. Its actual length, rather
/// than the last UI snapshot, is the only offset trusted on a fresh attempt.
final class Part: @unchecked Sendable {
    let index: Int
    let offset: Int64
    let length: Int64?
    let handle: FileHandle
    private(set) var written: Int64

    init(path: URL, plan: Plan, index: Int) throws {
        self.index = index
        let width = (plan.length ?? 0) / Int64(plan.count)
        offset = Int64(index) * width
        if let total = plan.length {
            length = index == plan.count - 1 ? total - offset : width
        } else {
            length = nil
        }

        let fd = open(path.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw systemError() }
        handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1,
              info.st_size <= (length ?? Int64.max) else { throw TransferError.invalidPartial }
        written = Int64(try handle.seekToEnd())
    }

    var isComplete: Bool { length == written }

    func append(_ data: Data) throws {
        if let length, Int64(data.count) > length - written { throw TransferError.incomplete }
        try handle.write(contentsOf: data)
        written += Int64(data.count)
    }
}

final class PartStore {
    private struct Manifest: Codable {
        let generation: UUID
        let plan: Plan
    }

    private let destination: URL
    private let directory: URL
    private let directoryLock: FileHandle
    private let manifestURL: URL
    private var manifest: Manifest?

    init(directory: URL, destination: URL) throws {
        let files = FileManager.default
        self.directory = directory
        self.destination = destination
        manifestURL = directory.appendingPathComponent("transfer.json")
        guard !destination.path.utf8.contains(0), !directory.path.utf8.contains(0),
              destination.deletingLastPathComponent().standardizedFileURL.path != directory.standardizedFileURL.path
        else { throw TransferError.invalidPartial }

        var info = stat()
        if lstat(destination.path, &info) == 0 { throw TransferError.destinationExists }
        guard errno == ENOENT else { throw systemError() }

        try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        let fd = open(directory.path, O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw systemError() }
        directoryLock = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(),
              info.st_mode & 0o022 == 0 else { throw TransferError.invalidPartial }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw TransferError.alreadyRunning }
    }

    func closeStore() { try? directoryLock.close() }

    func openParts(for plan: Plan) throws -> [Part] {
        let previous = try readManifest()
        let current: Manifest
        if let previous, previous.plan == plan, plan.validator != nil {
            current = previous
        } else {
            current = Manifest(generation: UUID(), plan: plan)
            try JSONEncoder().encode(current).write(to: manifestURL, options: .atomic)
            if let previous { removeParts(previous) }
        }
        manifest = current
        return try (0..<plan.count).map { index in
            try Part(path: path(current, index), plan: plan, index: index)
        }
    }

    private func readManifest() throws -> Manifest? {
        let fd = open(manifestURL.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        if fd < 0 {
            if errno == ENOENT { return nil }
            throw systemError()
        }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1, info.st_size < 65_536,
              let data = try FileHandle(fileDescriptor: fd, closeOnDealloc: false).readToEnd(),
              let state = try? JSONDecoder().decode(Manifest.self, from: data),
              (1...8).contains(state.plan.count) else { throw TransferError.invalidPartial }
        return state
    }

    private func path(_ state: Manifest, _ index: Int) -> URL {
        directory.appendingPathComponent("\(state.generation.uuidString)-\(index).part")
    }

    private func removeParts(_ state: Manifest) {
        for index in 0..<state.plan.count { _ = unlink(path(state, index).path) }
    }

    /// Stage on the destination volume. Exclusive publication protects both
    /// preexisting files and a name claimed by another app during download.
    func publish(_ parts: [Part], control: TransferControl) throws {
        guard let manifest, !parts.isEmpty else { throw TransferError.invalidPartial }
        let temporary = destination.deletingLastPathComponent()
            .appendingPathComponent(".idm-\(UUID().uuidString).download")
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw systemError() }
        defer { _ = unlink(temporary.path) }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        for part in parts {
            guard part.length == nil || part.isComplete else { throw TransferError.incomplete }
            try part.handle.seek(toOffset: 0)
            var remaining = part.written
            while remaining > 0 {
                try control.check()
                guard let data = try part.handle.read(upToCount: Int(min(remaining, 1_048_576))),
                      !data.isEmpty else { throw TransferError.incomplete }
                try output.write(contentsOf: data)
                remaining -= Int64(data.count)
            }
        }
        #if os(macOS)
        let timestamp = String(Int(Date().timeIntervalSince1970), radix: 16)
        let flag = "0081;\(timestamp);IDM;\(UUID().uuidString)"
        let result = flag.withCString { fsetxattr(fd, "com.apple.quarantine", $0, flag.utf8.count, 0, 0) }
        guard result == 0 else { throw systemError() }
        #endif
        try output.synchronize()
        try output.close()
        try control.check()
        #if os(macOS)
        let status = renamex_np(temporary.path, destination.path, UInt32(RENAME_EXCL))
        #else
        let status = link(temporary.path, destination.path)
        #endif
        if status != 0 {
            if errno == EEXIST { throw TransferError.destinationExists }
            throw systemError()
        }
        removeParts(manifest)
        _ = unlink(manifestURL.path)
    }
}
