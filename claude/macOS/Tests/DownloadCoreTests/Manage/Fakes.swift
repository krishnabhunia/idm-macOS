import Foundation
import Testing
@testable import DownloadCore

/// A server whose every step is set by the test.
final class FakeTransfer: Transferring, @unchecked Sendable { // Guarded by `lock`.
    struct Live {
        var request: TransferRequest
        var onEvent: @Sendable (TransferEvent) -> Void
        var outcome: AsyncThrowingStream<TransferCheckpoint, any Error>.Continuation
        var checkpoint: TransferCheckpoint
    }

    private let lock = NSLock()
    private var answers: [String: Result<ProbeResult, DownloadFailure>] = [:]
    private var live: [String: Live] = [:]
    private var _probes: [TransferRequest] = []
    private var _runs: [TransferRequest] = []
    private var gates: [String: Int] = [:]
    private var running = 0, mostRunning = 0
    /// Runs that go on for a while after they were cancelled.
    private var _stopsSlowly = false

    var probes: [TransferRequest] { lock.withLock { _probes } }
    var runs: [TransferRequest] { lock.withLock { _runs } }
    var mostProbesAtOnce: Int { lock.withLock { mostRunning } }
    var stopsSlowly: Bool {
        get { lock.withLock { _stopsSlowly } }
        set { lock.withLock { _stopsSlowly = newValue } }
    }

    static func file(_ url: String, size: Int64? = 1000, resumes: Bool = true, name: String? = nil, type: String? = nil, etag: String? = "\"1\"") -> ProbeResult {
        ProbeResult(finalURL: URL(string: url)!, suggestedName: name, mimeType: type, totalBytes: size, acceptsRanges: resumes,
                    validator: .init(etag: etag))
    }

    func answer(_ url: String, _ result: Result<ProbeResult, DownloadFailure>) { lock.withLock { answers[url] = result } }
    /// The next check of `url` takes this long.
    func delay(_ url: String, milliseconds: Int) { lock.withLock { gates[url] = milliseconds } }

    private func result(for url: URL) throws -> ProbeResult {
        try lock.withLock { answers[url.absoluteString] }?.get() ?? Self.file(url.absoluteString)
    }

    func probe(_ request: TransferRequest) async throws -> ProbeResult {
        let wait = lock.withLock { () -> Int? in
            _probes.append(request)
            running += 1
            mostRunning = max(mostRunning, running)
            return gates.removeValue(forKey: request.url.absoluteString)
        }
        defer { lock.withLock { running -= 1 } }
        if let wait { try await Task.sleep(for: .milliseconds(wait)) } else { await Task.yield() }
        return try result(for: request.url)
    }

    func run(_ request: TransferRequest, onEvent: @escaping @Sendable (TransferEvent) -> Void) async throws -> TransferCheckpoint {
        let (outcomes, outcome) = AsyncThrowingStream.makeStream(of: TransferCheckpoint.self)
        let key = request.url.absoluteString
        lock.withLock { _runs.append(request) }
        let answer = try result(for: request.url)
        let checkpoint = request.checkpoint ?? TransferCheckpoint(
            finalURL: answer.finalURL, totalBytes: answer.totalBytes, acceptsRanges: answer.acceptsRanges, validator: answer.validator,
            segments: [Segment(index: 0, start: 0, end: answer.totalBytes.map { $0 - 1 })])
        if !FileManager.default.fileExists(atPath: request.partFile.path) { try Data().write(to: request.partFile) }
        onEvent(.connected(answer))
        lock.withLock { live[key] = Live(request: request, onEvent: onEvent, outcome: outcome, checkpoint: checkpoint) }
        return try await withTaskCancellationHandler {
            do {
                for try await checkpoint in outcomes { return checkpoint }
                throw CancellationError()
            } catch let error as CancellationError {
                if stopsSlowly {
                    try? await Task.detached { try await Task.sleep(for: .milliseconds(50)) }.value
                    onEvent(.progress(TransferProgress(received: 999, total: 1000, bytesPerSecond: 999)))
                }
                sendCheckpoint(key)
                throw error
            } catch {
                sendCheckpoint(key)
                throw error
            }
        } onCancel: { outcome.finish(throwing: CancellationError()) }
    }

    private func sendCheckpoint(_ key: String) {
        guard let run = lock.withLock({ live.removeValue(forKey: key) }) else { return }
        run.onEvent(.checkpoint(run.checkpoint))
    }

    func isRunning(_ url: String) -> Bool { lock.withLock { live[url] != nil } }

    /// Bytes that arrived so far.
    func receive(_ url: String, _ bytes: Int64, speed: Double = 100) {
        let run = lock.withLock { () -> Live? in
            live[url]?.checkpoint.segments[0].received = bytes
            return live[url]
        }
        guard let run else { Issue.record("\(url) is not running"); return }
        try? Data(count: Int(bytes)).write(to: run.request.partFile)
        run.onEvent(.progress(TransferProgress(received: bytes, total: run.checkpoint.totalBytes, bytesPerSecond: speed)))
    }

    func finish(_ url: String) {
        guard var run = lock.withLock({ live.removeValue(forKey: url) }) else { Issue.record("\(url) is not running"); return }
        let size = run.checkpoint.totalBytes ?? 1000
        run.checkpoint.segments[0].end = size - 1
        run.checkpoint.segments[0].received = size
        try? Data(count: Int(size)).write(to: run.request.partFile)
        run.outcome.yield(run.checkpoint)
    }

    func fail(_ url: String, _ failure: DownloadFailure) {
        guard let run = lock.withLock({ live[url] }) else { Issue.record("\(url) is not running"); return }
        run.outcome.finish(throwing: failure)
    }
}

final class FakeMedia: MediaFetching, @unchecked Sendable { // Guarded by `lock`.
    private let lock = NSLock()
    private var _found: [URL: FoundMedia] = [:]
    private var _inspected: [URL] = []
    private var _requests: [MediaRequest] = []
    private var events: (@Sendable (MediaEvent) -> Void)?
    private var outcome: AsyncThrowingStream<String, any Error>.Continuation?

    var inspected: [URL] { lock.withLock { _inspected } }
    var requests: [MediaRequest] { lock.withLock { _requests } }
    func set(_ found: FoundMedia, for url: URL) { lock.withLock { _found[url] = found } }

    func inspect(_ url: URL, title: String, page: URL?, context: RequestContext) async throws -> FoundMedia {
        lock.withLock { _inspected.append(url) }
        await Task.yield()
        return lock.withLock { _found[url] } ?? FoundMedia(title: title, page: page, context: context)
    }

    func run(_ request: MediaRequest, onEvent: @escaping @Sendable (MediaEvent) -> Void) async throws -> URL {
        let (outcomes, outcome) = AsyncThrowingStream.makeStream(of: String.self)
        lock.withLock {
            events = onEvent
            self.outcome = outcome
            _requests.append(request)
        }
        return try await withTaskCancellationHandler {
            for try await type in outcomes {
                let file = request.output.appendingPathExtension(type)
                try Data(count: 500).write(to: file)
                return file
            }
            throw CancellationError()
        } onCancel: { outcome.finish(throwing: CancellationError()) }
    }

    func send(_ event: MediaEvent) { lock.withLock { events }?(event) }
    func finish(as type: String) { _ = lock.withLock { outcome }?.yield(type) }
    func fail(_ failure: DownloadFailure) { lock.withLock { outcome }?.finish(throwing: failure) }
}

actor FakeLimiter: SpeedLimiting {
    private(set) var total: Int64?
    private(set) var each: [UUID: Int64] = [:]
    func acquire(_ bytes: Int, for id: UUID) async throws {}
    func setTotal(_ bytesPerSecond: Int64?) { total = bytesPerSecond }
    func setLimit(_ bytesPerSecond: Int64?, for id: UUID) { each[id] = bytesPerSecond }
}

@MainActor
final class FakeSystem: SystemServices {
    struct Refused: Error {}
    var isAwake = false, refuses = false
    var free: Int64? = 1_000_000_000
    /// For folders on the second disk of `Bench.secondDisk`, when that is not the same.
    var freeOnSecondDisk: Int64?
    var actions: [String] = []
    var trashed: [String] = [], opened: [String] = [], marked: [String] = []
    func setKeepsAwake(_ awake: Bool) { isAwake = awake }
    func sleepNow() throws { if refuses { throw Refused() } else { actions.append("sleep") } }
    func shutDown() throws { if refuses { throw Refused() } else { actions.append("shutDown") } }
    func quit() { actions.append("quit") }
    func markAsDownloaded(_ file: URL, from source: URL, page: URL?) { marked.append(file.lastPathComponent) }
    func moveToTrash(_ file: URL) throws {
        if refuses { throw Refused() }
        trashed.append(file.lastPathComponent)
        try FileManager.default.removeItem(at: file)
    }
    func open(_ file: URL) { opened.append(file.lastPathComponent) }
    func freeSpace(at folder: URL) -> Int64? { folder.path.hasPrefix(Bench.secondDisk.path) ? freeOnSecondDisk ?? free : free }
}

final class Clock: @unchecked Sendable { // Guarded by `lock`.
    private let lock = NSLock()
    private var _now: Date
    init(_ now: Date) { _now = now }
    var now: Date {
        get { lock.withLock { _now } }
        set { lock.withLock { _now = newValue } }
    }
}

/// A manager with fakes around it, in a folder of its own.
@MainActor
final class Bench {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("manager-\(UUID())", isDirectory: true)
    let transfer = FakeTransfer()
    let media = FakeMedia()
    let limiter = FakeLimiter()
    let system = FakeSystem()
    let credentials = MemoryCredentialStore()
    let clock: Clock
    let calendar: Calendar
    private(set) var manager: DownloadManager
    private(set) var events: [ManagerEvent] = []

    /// Linux has a second volume in memory. A Mac has none to count on.
    nonisolated static let secondDisk = URL(fileURLWithPath: "/dev/shm", isDirectory: true)
    nonisolated static var hasSecondDisk: Bool {
        FileMover.volume(of: secondDisk) ?? 0 != FileMover.volume(of: FileManager.default.temporaryDirectory)
    }

    var downloads: URL { folder.appendingPathComponent("Downloads", isDirectory: true) }

    /// Wednesday 2 December 2026, 12:00.
    init(now: String = "2026-12-02 12:00", timeZone: String = "UTC", asks: Bool = false) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timeZone)!
        self.calendar = calendar
        clock = Clock(Self.date(now, calendar))
        manager = DownloadManager(.init(folder: folder, downloadsFolder: folder, transfer: transfer, media: media, limiter: limiter,
                                        credentials: credentials, system: system))
        manager = makeManager()
        manager.settings.showsFileInfo = asks
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    private func makeManager() -> DownloadManager {
        let clock = clock
        let manager = DownloadManager(.init(folder: folder, downloadsFolder: downloads, transfer: transfer, media: media, limiter: limiter,
                                            credentials: credentials, system: system, now: { clock.now }, calendar: calendar))
        manager.onEvent = { [weak self] in self?.events.append($0) }
        return manager
    }

    /// Quits and opens the app again.
    func relaunch(at time: String? = nil) async {
        await manager.shutdown()
        if let time { clock.now = Self.date(time, calendar) }
        events = []
        manager = makeManager()
        await manager.start()
    }

    static func date(_ text: String, _ calendar: Calendar) -> Date {
        let parts = text.split { "- :".contains($0) }.compactMap { Int($0) }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: parts[3], minute: parts[4]))!
    }

    func go(to time: String) {
        clock.now = Self.date(time, calendar)
        manager.tick()
    }

    func pass(_ seconds: Double) {
        clock.now += seconds
        manager.tick()
    }

    /// Adds files the way the batch window does. "a.zip" becomes https://example.org/a.zip.
    @discardableResult
    func add(_ names: String..., to queue: UUID? = nil) -> [UUID] {
        manager.addBatch(names.map { manager.batchEntry(for: url($0)) }, folder: nil, categoryID: nil, start: queue.map(BatchStart.queue) ?? .now)
    }

    func url(_ name: String) -> URL { URL(string: address(name))! }
    func address(_ name: String) -> String { "https://example.org/" + name }

    func state(_ id: UUID) -> DownloadState? { manager.item(id)?.state }

    func until(_ what: Comment, _ isTrue: () -> Bool, at location: SourceLocation = #_sourceLocation) async {
        for _ in 0..<5000 {
            if isTrue() { return }
            try? await Task.sleep(for: .milliseconds(1))
        }
        Issue.record("Timed out: \(what)", sourceLocation: location)
    }

    /// Long enough for anything that should not happen to show up.
    func settle() async { try? await Task.sleep(for: .milliseconds(30)) }

    func untilRunning(_ name: String, at location: SourceLocation = #_sourceLocation) async {
        await until("\(name) runs", { transfer.isRunning(address(name)) }, at: location)
        await until("\(name) is downloading", {
            manager.items.first { $0.url == url(name) }.map { $0.state == .downloading } ?? true
        }, at: location)
    }

    func receive(_ name: String, _ bytes: Int64, at location: SourceLocation = #_sourceLocation) async {
        await untilRunning(name, at: location)
        transfer.receive(address(name), bytes)
        await until("\(name) has \(bytes) bytes", {
            manager.items.contains { $0.url == url(name) && $0.receivedBytes == bytes } ||
                manager.pending.contains { $0.url == url(name) && $0.fetchedBytes == bytes }
        }, at: location)
    }

    func finish(_ name: String, at location: SourceLocation = #_sourceLocation) async {
        await untilRunning(name, at: location)
        transfer.finish(address(name))
        await until("\(name) finishes", { manager.items.first { $0.url == url(name) }?.state != .downloading && !transfer.isRunning(address(name)) }, at: location)
    }

    func fail(_ name: String, _ failure: DownloadFailure, at location: SourceLocation = #_sourceLocation) async {
        await untilRunning(name, at: location)
        let id = manager.items.first { $0.url == url(name) }?.id
        transfer.fail(address(name), failure)
        await until("\(name) fails", { id.map { manager.runs[$0] == nil } ?? true }, at: location)
    }

    func partExists(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: manager.partFile(id).path) }
    func fileExists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: downloads.appendingPathComponent(path).path) }
    func write(_ path: String) throws {
        let file = downloads.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("old".utf8).write(to: file)
    }

    var asked: [PendingDownload] { events.compactMap { if case .askAbout(let pending) = $0 { pending } else { nil } } }
    var reports: [QueueReport] { events.compactMap { if case .queueFinished(let report) = $0 { report } else { nil } } }
    /// "started", "failed" and so on, for one download.
    func events(of id: UUID) -> [String] {
        events.compactMap {
            switch $0 {
            case .started(id): "started"
            case .finished(id): "finished"
            case .failed(id): "failed"
            case .urlExpired(id): "urlExpired"
            case .loginNeeded(id): "loginNeeded"
            case .cannotResume(id, let size): "cannotResume \(size ?? 0)"
            default: nil
            }
        }
    }
}
