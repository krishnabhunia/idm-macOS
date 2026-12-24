import Foundation
import Synchronization

/// Joins with FFmpeg, when the user has installed it. Nothing is encoded again.
public struct FFmpegJoiner: MediaJoining {
    /// Where Homebrew and MacPorts put it. An app does not see the PATH of the user's shell.
    public static let usualFolders = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"]

    /// The installed `ffmpeg`, or nil.
    public static func installedURL(in folders: [String] = usualFolders) -> URL? {
        folders.map { URL(fileURLWithPath: $0).appendingPathComponent("ffmpeg") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    private let folders: [String]
    public init(folders: [String] = usualFolders) { self.folders = folders }

    public func canJoin(pieceType: String, hasSeparateAudio: Bool, container: String) async -> Bool {
        guard Self.installedURL(in: folders) != nil, Self.formats[pieceType] != nil else { return false }
        return container == "webm" ? pieceType == "webm" : ["mp4", "m4a"].contains(container)
    }

    public func join(video: URL?, audio: URL?, output: URL) async throws {
        guard let tool = Self.installedURL(in: folders) else { throw DownloadFailure.joiningFailed("FFmpeg is not installed.") }
        let inputs = [video, audio].compactMap { $0 }
        var facts: [Facts] = []
        for input in inputs { facts.append(try await Self.facts(about: input, tool: tool)) }

        var arguments = ["-nostdin", "-hide_banner", "-loglevel", "error"]
        for (index, input) in inputs.enumerated() {
            // FFmpeg moves each file to zero. Keep a small difference between picture and sound, or they drift apart.
            if index == 1, let first = facts[0].start, let second = facts[1].start, inputs[0].pathExtension == input.pathExtension,
               abs(second - first) < 5 {
                arguments += ["-itsoffset", String(second - first)]
            }
            arguments += Self.input(input)
        }
        if inputs.count == 2 { arguments += ["-map", "0:v:0", "-map", "1:a:0"] }
        if video == nil { arguments += ["-vn"] }
        arguments += ["-c", "copy"]
        // Without this name for H.265, QuickTime does not play it.
        if facts.contains(where: \.isHEVC), output.pathExtension != "webm" { arguments += ["-tag:v", "hvc1"] }
        if output.pathExtension != "webm" { arguments += ["-movflags", "+faststart"] }

        let temporary = output.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).joining")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let format = ["webm": "webm", "m4a": "ipod"][output.pathExtension] ?? "mp4"
        let result = try await Self.run(tool, arguments + ["-f", format, temporary.path])
        guard result.status == 0 else {
            let line = result.log.split(whereSeparator: \.isNewline).last.map(String.init)
            throw DownloadFailure.joiningFailed(line ?? "FFmpeg stopped with code \(result.status).")
        }
        try FileManager.default.moveItem(at: temporary, to: output)
    }

    /// Our file types and FFmpeg's names for them.
    private static let formats = ["ts": "mpegts", "mp4": "mov", "webm": "matroska", "aac": "aac", "mp3": "mp3"]

    /// Names the format, so FFmpeg does not guess: a server could send a playlist that points to files on this Mac.
    private static func input(_ file: URL) -> [String] {
        (formats[file.pathExtension].map { ["-f", $0] } ?? []) + ["-protocol_whitelist", "file", "-i", file.path]
    }

    private struct Facts { var start: Double?; var isHEVC: Bool }

    /// FFmpeg describes a file when it is given no output. It also reports that as an error, which is expected here.
    private static func facts(about file: URL, tool: URL) async throws -> Facts {
        let log = try await run(tool, ["-nostdin", "-hide_banner"] + input(file)).log
        let start = log.range(of: ", start: ").map { log[$0.upperBound...].prefix { $0.isNumber || $0 == "." || $0 == "-" } }
        return Facts(start: start.flatMap { Double($0) }, isHEVC: log.contains("Video: hevc"))
    }

    private static func run(_ tool: URL, _ arguments: [String]) async throws -> (status: Int32, log: String) {
        // A file instead of a pipe: a pipe that nobody empties in time would stop FFmpeg.
        let log = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).log")
        _ = FileManager.default.createFile(atPath: log.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: log) }
        let output = try FileHandle(forWritingTo: log)
        defer { try? output.close() }

        let process = Process()
        process.executableURL = tool
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = output
        let status = try await RunningProcess(process).run()
        try Task.checkCancellation()
        return (status, String(decoding: (try? Data(contentsOf: log)) ?? Data(), as: UTF8.self))
    }
}

/// Runs a process once. `@unchecked` because `process` is not `Sendable` everywhere; the lock guards every use of it.
private final class RunningProcess: @unchecked Sendable {
    private let lock = NSLock()
    private let process: Process
    private var isCancelled = false

    init(_ process: Process) { self.process = process }

    /// The exit code. Cancelling the task stops the process.
    func run() async throws -> Int32 {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock {
                    if isCancelled { return continuation.resume(throwing: CancellationError()) }
                    process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
                    do { try process.run() } catch {
                        process.terminationHandler = nil
                        continuation.resume(throwing: DownloadFailure.joiningFailed(error.localizedDescription))
                    }
                }
            }
        } onCancel: {
            lock.withLock {
                isCancelled = true
                // Not `terminate()`: a process started from a background thread may have that signal blocked.
                // Killing is harmless, because the unfinished file is deleted anyway.
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
    }
}
