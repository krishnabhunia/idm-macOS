import Foundation
import Synchronization
import Testing
@testable import DownloadCore

/// Collects the events of a run.
///
/// `@unchecked Sendable`: the state is guarded by `lock`.
private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [(time: ContinuousClock.Instant, event: TransferEvent)] = []

    func add(_ event: TransferEvent) { lock.withLock { events.append((.now, event)) } }

    var connected: [ProbeResult] { all { if case .connected(let result) = $0 { result } else { nil } } }
    var progress: [TransferProgress] { all { if case .progress(let progress) = $0 { progress } else { nil } } }
    var checkpoints: [TransferCheckpoint] { all { if case .checkpoint(let checkpoint) = $0 { checkpoint } else { nil } } }
    var lastIsCheckpoint: Bool { lock.withLock { if case .checkpoint = events.last?.event { true } else { false } } }
    var mostConnections: Int { progress.map(\.connections.count).max() ?? 0 }

    private func all<T>(_ pick: (TransferEvent) -> T?) -> [T] { lock.withLock { events.compactMap { pick($0.event) } } }
}

private let megabyte = 1_000_000

/// Bytes without a pattern that repeats at segment borders.
private func randomBody(_ count: Int, seed: UInt64 = 1) -> Data {
    var state = seed
    let words = (0..<(count / 8 + 1)).map { _ in
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state ^ (state >> 29)
    }
    return words.withUnsafeBytes { Data($0.prefix(count)) }
}

@Suite(.timeLimit(.minutes(1))) final class HTTPTransferTests {
    private let server: TestHTTPServer
    private let folder: TemporaryFolder
    private let partFile: URL

    init() throws {
        server = try TestHTTPServer()
        folder = try TemporaryFolder()
        partFile = folder.url.appendingPathComponent("file.part")
    }

    deinit { server.stop() }

    /// A new one each time, as after a restart of the app.
    private func transfer(limiter: any SpeedLimiting = SpeedLimiter(), tries: Int = 5,
                          freeSpace: @escaping @Sendable (URL) -> Int64? = PartFile.freeSpace,
                          sync: @escaping @Sendable (PartFile) throws -> Void = { try $0.sync() }) -> HTTPTransfer {
        HTTPTransfer(limiter: limiter, tuning: .init(smallestSegment: 100_000, tries: tries, firstWait: .milliseconds(10), freeSpace: freeSpace,
                                                     sync: sync))
    }

    private func request(_ path: String = "/file.zip", connections: Int = 4, checkpoint: TransferCheckpoint? = nil,
                         credential: Credential? = nil, cookies: String? = nil) -> TransferRequest {
        TransferRequest(id: UUID(), url: server.url(path), partFile: partFile, context: .init(cookies: cookies), credential: credential,
                        connections: connections, checkpoint: checkpoint)
    }

    private func written() throws -> Data { try Data(contentsOf: partFile) }

    /// Runs until at least `bytes` are written, then pauses. Returns the last checkpoint.
    private func pause(_ request: TransferRequest, after bytes: Int64) async throws -> TransferCheckpoint {
        let recorder = Recorder()
        let transfer = transfer()
        let task = Task { try await transfer.run(request, onEvent: recorder.add) }
        while (recorder.progress.last?.received ?? 0) < bytes { try await Task.sleep(for: .milliseconds(20)) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(recorder.lastIsCheckpoint)
        let checkpoint = try #require(recorder.checkpoints.last)
        #expect(checkpoint.receivedBytes >= bytes)
        #expect(!checkpoint.isComplete)
        return checkpoint
    }

    /// A pause at about a third of a file that has an ETag.
    private func pausedDownload(of body: Data) async throws -> TransferCheckpoint {
        var resource = TestHTTPServer.Resource(body)
        resource.etag = "\"one\""
        // Slow enough to pause it in time on a busy Mac.
        resource.bytesPerSecond = body.count / 12
        server["/file.zip"] = resource
        let checkpoint = try await pause(request(), after: Int64(body.count / 3))
        server["/file.zip"]?.bytesPerSecond = nil
        return checkpoint
    }

    // MARK: Whole files

    @Test func usesSeveralConnections() async throws {
        let body = randomBody(3 * megabyte)
        server["/file.zip"] = .init(body)
        server["/file.zip"]?.bytesPerSecond = 700_000
        let recorder = Recorder()
        let checkpoint = try await transfer().run(request(), onEvent: recorder.add)
        #expect(try written() == body)
        #expect(checkpoint.isComplete)
        #expect(checkpoint.totalBytes == Int64(body.count))
        #expect(checkpoint.acceptsRanges)
        #expect(server.mostConnections(for: "/file.zip") >= 4)
        #expect(recorder.connected.count == 1)
        #expect(recorder.connected.first?.totalBytes == Int64(body.count))
        #expect(recorder.lastIsCheckpoint)
        let last = try #require(recorder.progress.last)
        #expect(last.received == last.total)
        #expect(last.connections.map(\.id) == [0, 1, 2, 3])
        #expect(last.connections.allSatisfy { $0.phase == .done })
    }

    @Test(arguments: [0, 1, 99_999, 200_001]) func fetchesSmallFiles(size: Int) async throws {
        let body = randomBody(size)
        server["/file.zip"] = .init(body)
        let checkpoint = try await transfer().run(request(), onEvent: { _ in })
        #expect(try written() == body)
        #expect(checkpoint.isComplete)
        #expect(checkpoint.totalBytes == Int64(size))
    }

    @Test func fetchesInOneStreamWithoutRangesOrSize() async throws {
        let body = randomBody(megabyte)
        for sendsLength in [true, false] {
            var resource = TestHTTPServer.Resource(body)
            resource.acceptsRanges = false
            resource.sendsLength = sendsLength
            server["/file.zip"] = resource
            let recorder = Recorder()
            let checkpoint = try await transfer().run(request(), onEvent: recorder.add)
            #expect(try written() == body)
            #expect(checkpoint.isComplete)
            #expect(!checkpoint.acceptsRanges)
            #expect(recorder.connected.first?.totalBytes == (sendsLength ? Int64(body.count) : nil))
        }
        #expect(server.requests.count == 2)
    }

    @Test func replacesOldDataWhenStartedAgain() async throws {
        try randomBody(500_000, seed: 9).write(to: partFile)
        let body = randomBody(200_000)
        server["/file.zip"] = .init(body)
        server["/file.zip"]?.sendsLength = false
        server["/file.zip"]?.acceptsRanges = false
        _ = try await transfer().run(request(), onEvent: { _ in })
        #expect(try written() == body)
    }

    @Test func splitsWhatIsLeftWhenAConnectionFinishes() async throws {
        let body = randomBody(2 * megabyte)
        // The first connection is slow, so the others run out of work early.
        var resource = TestHTTPServer.Resource(body)
        resource.bytesPerSecond = megabyte
        resource.slowStart = (offset: 0, bytesPerSecond: 50_000)
        server["/file.zip"] = resource
        let checkpoint = try await transfer().run(request(), onEvent: { _ in })
        #expect(try written() == body)
        #expect(checkpoint.segments.count > 4)
        #expect(checkpoint.segments.map(\.start) == checkpoint.segments.map(\.start).sorted())
        // The slow one gave away a part of its quarter.
        #expect(checkpoint.segments[0].length! < Int64(body.count / 4))
    }

    // MARK: Probe

    @Test func probeReportsWhatTheServerSays() async throws {
        var resource = TestHTTPServer.Resource(randomBody(12_345))
        resource.etag = "\"abc\""
        resource.lastModified = "Tue, 01 Dec 2026 10:00:00 GMT"
        resource.contentType = "application/zip; charset=binary"
        resource.disposition = "attachment; filename*=UTF-8''r%C3%A9sum%C3%A9.zip"
        server["/get"] = resource
        let result = try await transfer().probe(request("/get"))
        #expect(result == ProbeResult(finalURL: server.url("/get"), suggestedName: "résumé.zip", mimeType: "application/zip", totalBytes: 12_345,
                                      acceptsRanges: true, validator: .init(etag: "\"abc\"", lastModified: "Tue, 01 Dec 2026 10:00:00 GMT")))
        #expect(server.requests.count == 1)
    }

    @Test func probeKnowsWhenRangesDoNotWork() async throws {
        let body = randomBody(200_000)
        var ignored = TestHTTPServer.Resource(body)
        ignored.acceptsRanges = false
        var wrong = TestHTTPServer.Resource(body)
        wrong.contentRange = "bytes 5-5/200000"
        var refused = TestHTTPServer.Resource(body)
        refused.refuse = { $0["range"] != nil ? 501 : nil }
        for resource in [ignored, wrong, refused] {
            server["/file.zip"] = resource
            let result = try await transfer().probe(request())
            #expect(!result.acceptsRanges)
            #expect(result.totalBytes == 200_000)
            _ = try await transfer().run(request(), onEvent: { _ in })
            #expect(try written() == body)
        }
    }

    @Test func probeOfAnEmptyFile() async throws {
        server["/file.zip"] = .init(Data())
        #expect(try await transfer().probe(request()).totalBytes == 0)
    }

    @Test func reportsRefusals() async throws {
        let expected: [Int: DownloadFailure] = [403: .forbidden, 404: .notFound, 410: .notFound, 500: .serverError(status: 500)]
        for (status, failure) in expected {
            server["/file.zip"] = .init(randomBody(100))
            server["/file.zip"]?.refuse = { _ in status }
            await #expect(throws: failure) { try await self.transfer().probe(self.request()) }
            await #expect(throws: failure) { try await self.transfer(tries: 1).run(self.request(), onEvent: { _ in }) }
        }
        #expect(!FileManager.default.fileExists(atPath: partFile.path))
    }

    @Test func reportsAnUnreachableServer() async throws {
        let request = TransferRequest(id: UUID(), url: URL(string: "http://127.0.0.1:1/file.zip")!, partFile: partFile)
        await #expect(throws: DownloadFailure.noConnection) { try await self.transfer(tries: 1).run(request, onEvent: { _ in }) }
    }

    // MARK: Pause and resume

    @Test func continuesFromAStoredCheckpoint() async throws {
        let body = randomBody(3 * megabyte)
        let checkpoint = try await pausedDownload(of: body)
        let stored = try JSONDecoder().decode(TransferCheckpoint.self, from: JSONEncoder().encode(checkpoint))
        // Every byte it counts is in the file.
        let part = try written()
        #expect(part.count == body.count)
        for segment in stored.segments {
            let range = Int(segment.start)..<Int(segment.start + segment.received)
            #expect(part[range] == body[range])
        }

        let before = server.requests.count
        let recorder = Recorder()
        let finished = try await transfer().run(request(connections: 3, checkpoint: stored), onEvent: recorder.add)
        #expect(try written() == body)
        #expect(finished.isComplete)
        #expect(recorder.connected.count == 1)
        #expect(recorder.progress.first!.received >= stored.receivedBytes)
        for request in server.requests.dropFirst(before) {
            #expect(request["if-range"] == "\"one\"")
            #expect(request.rangeStart != 0)
        }
    }

    @Test func aFinishedCheckpointNeedsNoServer() async throws {
        server["/file.zip"] = .init(randomBody(300_000))
        let finished = try await transfer().run(request(), onEvent: { _ in })
        let count = server.requests.count
        #expect(try await transfer().run(request(checkpoint: finished), onEvent: { _ in }) == finished)
        #expect(server.requests.count == count)
    }

    @Test func startsAgainWhenThePartFileIsGone() async throws {
        let body = randomBody(megabyte)
        let checkpoint = try await pausedDownload(of: body)
        try FileManager.default.removeItem(at: partFile)
        _ = try await transfer().run(request(checkpoint: checkpoint), onEvent: { _ in })
        #expect(try written() == body)
    }

    @Test func neverJoinsPartsOfDifferentFiles() async throws {
        let checkpoint = try await pausedDownload(of: randomBody(megabyte))
        let part = try written()

        var changed = TestHTTPServer.Resource(randomBody(megabyte + 5, seed: 2))
        changed.etag = "\"two\""
        server["/file.zip"] = changed
        await #expect(throws: DownloadFailure.fileChanged(newSize: Int64(megabyte + 5))) {
            try await self.transfer().run(self.request(checkpoint: checkpoint), onEvent: { _ in })
        }
        // The same size, but another ETag, from a server that ignores If-Range.
        changed = .init(randomBody(megabyte, seed: 3))
        changed.etag = "\"three\""
        changed.ignoresIfRange = true
        server["/file.zip"] = changed
        await #expect(throws: DownloadFailure.fileChanged(newSize: Int64(megabyte))) {
            try await self.transfer().run(self.request(checkpoint: checkpoint), onEvent: { _ in })
        }
        // The same file, but the server has stopped offering ranges.
        changed = .init(randomBody(megabyte))
        changed.etag = "\"one\""
        changed.acceptsRanges = false
        server["/file.zip"] = changed
        await #expect(throws: DownloadFailure.fileChanged(newSize: nil)) {
            try await self.transfer().run(self.request(checkpoint: checkpoint), onEvent: { _ in })
        }
        #expect(try written() == part)
    }

    @Test(arguments: [("W/\"v0\"", "W/\"v1\""), ("\"v0\"", "W/\"v1\""), ("W/\"v0\"", "\"v1\"")])
    func aWeakETagAlsoShowsAChange(before: String, after: String) async throws {
        var resource = TestHTTPServer.Resource(randomBody(megabyte))
        resource.etag = before
        resource.ignoresIfRange = true
        resource.bytesPerSecond = megabyte / 4
        server["/file.zip"] = resource
        let checkpoint = try await pause(request(), after: Int64(megabyte / 3))
        let part = try written()
        resource.body = randomBody(megabyte, seed: 2)
        resource.etag = after
        resource.bytesPerSecond = nil
        server["/file.zip"] = resource
        await #expect(throws: DownloadFailure.fileChanged(newSize: Int64(megabyte))) {
            try await self.transfer().run(self.request(checkpoint: checkpoint), onEvent: { _ in })
        }
        #expect(try written() == part)
    }

    @Test func theSameWeakETagIsNoChange() async throws {
        let body = randomBody(megabyte)
        var resource = TestHTTPServer.Resource(body)
        resource.etag = "W/\"v0\""
        resource.bytesPerSecond = megabyte / 4
        server["/file.zip"] = resource
        let checkpoint = try await pause(request(), after: Int64(megabyte / 3))
        server["/file.zip"]?.bytesPerSecond = nil
        _ = try await transfer().run(request(checkpoint: checkpoint), onEvent: { _ in })
        #expect(try written() == body)
    }

    @Test func anExpiredURLKeepsTheData() async throws {
        let body = randomBody(megabyte)
        let checkpoint = try await pausedDownload(of: body)
        let part = try written()
        server["/file.zip"]?.refuse = { _ in 403 }
        let recorder = Recorder()
        await #expect(throws: DownloadFailure.forbidden) {
            try await self.transfer().run(self.request(checkpoint: checkpoint), onEvent: recorder.add)
        }
        #expect(recorder.checkpoints.last == checkpoint)
        #expect(try written() == part)

        // The same file under a new URL.
        server["/new.zip"] = server["/file.zip"]
        server["/new.zip"]?.refuse = nil
        _ = try await transfer().run(request("/new.zip", checkpoint: checkpoint), onEvent: { _ in })
        #expect(try written() == body)
    }

    // MARK: Trouble on the way

    @Test func survivesLostConnections() async throws {
        let body = randomBody(2 * megabyte)
        server["/file.zip"] = .init(body)
        server["/file.zip"]?.drops = [150_000, 0, 30_000, -1, 70_000, 0, 1]
        server["/file.zip"]?.statuses = [0, 0, 500, 0, 503]
        _ = try await transfer().run(request(), onEvent: { _ in })
        #expect(try written() == body)
    }

    @Test func aServerThatAlwaysCutsOffStillGetsThere() async throws {
        let body = randomBody(500_000)
        server["/file.zip"] = .init(body)
        server["/file.zip"]?.drops = Array(repeating: 40_000, count: 50)
        _ = try await transfer().run(request(connections: 1), onEvent: { _ in })
        #expect(try written() == body)
    }

    @Test func givesUpAfterFiveMoreTries() async throws {
        server["/file.zip"] = .init(randomBody(100_000))
        server["/file.zip"]?.refuse = { _ in 503 }
        await #expect(throws: DownloadFailure.serverError(status: 503)) { try await self.transfer().run(self.request(), onEvent: { _ in }) }
        #expect(server.requests.count == 6)
    }

    @Test func aTruncatedBodyIsNeverComplete() async throws {
        server["/file.zip"] = .init(randomBody(300_000))
        server["/file.zip"]?.drops = [120_000] + Array(repeating: 0, count: 20)
        let recorder = Recorder()
        await #expect(throws: DownloadFailure.noConnection) {
            try await self.transfer().run(self.request(connections: 1), onEvent: recorder.add)
        }
        #expect(recorder.checkpoints.last?.receivedBytes == 120_000)
        #expect(recorder.checkpoints.last?.isComplete == false)
    }

    @Test func withoutRangesALostConnectionSkipsWhatItHas() async throws {
        let body = randomBody(400_000)
        var resource = TestHTTPServer.Resource(body)
        resource.acceptsRanges = false
        resource.etag = "\"one\""
        resource.drops = [250_000, 100_000]
        server["/file.zip"] = resource
        let recorder = Recorder()
        _ = try await transfer().run(request(), onEvent: recorder.add)
        #expect(try written() == body)
        #expect(recorder.progress.map(\.received) == recorder.progress.map(\.received).sorted())

        // Without an ETag or a date nothing shows that it is the same file, and nothing shows that it is another one.
        // The caller may start again from zero.
        resource.etag = nil
        resource.drops = [250_000]
        server["/file.zip"] = resource
        await #expect(throws: DownloadFailure.noConnection) { try await self.transfer().run(self.request(), onEvent: { _ in }) }
        _ = try await transfer().run(request(), onEvent: { _ in })
        #expect(try written() == body)
    }

    @Test func withoutRangesARealChangeIsStillReported() async throws {
        var resource = TestHTTPServer.Resource(randomBody(400_000))
        resource.acceptsRanges = false
        resource.drops = [250_000]
        resource.bytesPerSecond = megabyte
        server["/file.zip"] = resource
        let server = server
        resource.body = randomBody(300_000, seed: 2)
        resource.drops = []
        let changed = resource
        await #expect(throws: DownloadFailure.fileChanged(newSize: 300_000)) {
            try await self.transfer().run(self.request()) { event in
                if case .connected = event { server["/file.zip"] = changed }
            }
        }
    }

    // MARK: Unusual answers

    @Test func aPartWithoutATotalIsNotTheWholeFile() async throws {
        let body = randomBody(megabyte)
        var resource = TestHTTPServer.Resource(body)
        resource.longestPart = 300_000
        resource.hidesTotal = true
        server["/file.zip"] = resource
        let result = try await transfer().probe(request())
        #expect(result.totalBytes == Int64(megabyte) && !result.acceptsRanges)
        let checkpoint = try await transfer().run(request(), onEvent: { _ in })
        #expect(try written() == body)
        #expect(checkpoint.totalBytes == Int64(megabyte) && !checkpoint.acceptsRanges)
    }

    @Test func shortPartsWithATotalAreAskedForOneAfterAnother() async throws {
        let body = randomBody(megabyte)
        server["/file.zip"] = .init(body)
        server["/file.zip"]?.longestPart = 300_000
        _ = try await transfer().run(request(connections: 1), onEvent: { _ in })
        #expect(try written() == body)
    }

    @Test(arguments: ["bytes 0-9223372036854775806/9223372036854775807", "bytes 0-5/-9", "bytes 0-9223372036854775807/*"])
    func sillySizesAreIgnored(range: String) async throws {
        let body = randomBody(200_000)
        server["/file.zip"] = .init(body)
        server["/file.zip"]?.contentRange = range
        _ = try await transfer(freeSpace: { _ in nil }).run(request(), onEvent: { _ in })
        #expect(try written() == body)
    }

    @Test(arguments: [403, 429, 503], [1, 3]) func usesFewerConnectionsWhenTheServerWantsThat(status: Int, allowed: Int) async throws {
        let body = randomBody(megabyte)
        var resource = TestHTTPServer.Resource(body)
        resource.maxConnections = allowed
        resource.busyStatus = status
        resource.bytesPerSecond = megabyte
        server["/file.zip"] = resource
        _ = try await transfer().run(request(connections: 6), onEvent: { _ in })
        #expect(try written() == body)
    }

    @Test(arguments: [403, 503]) func oneConnectionReadsOnWhenItIsTheOnlyOneAllowed(status: Int) async throws {
        let body = randomBody(megabyte)
        var resource = TestHTTPServer.Resource(body)
        // Like a link that works once.
        resource.refuse = { $0.rangeStart == 0 ? nil : status }
        resource.bytesPerSecond = 2 * megabyte
        server["/file.zip"] = resource
        let recorder = Recorder()
        _ = try await transfer().run(request(), onEvent: recorder.add)
        #expect(try written() == body)
        #expect(server.requests.filter { $0.rangeStart == 0 }.count == 1)
        #expect(recorder.progress.last?.connections.map(\.id) == [0])
    }

    @Test func refusesAWrongPart() async throws {
        let body = randomBody(megabyte)
        let checkpoint = try await pausedDownload(of: body)
        let part = try written()
        server["/file.zip"]?.contentRange = "bytes 0-999999/1000000"
        await #expect(throws: DownloadFailure.self) {
            try await self.transfer().run(self.request(checkpoint: checkpoint), onEvent: { _ in })
        }
        #expect(try written() == part)
    }

    @Test func refusesAWebPageInsteadOfAFile() async throws {
        var page = TestHTTPServer.Resource(Data("<html>Please log in</html>".utf8))
        page.contentType = "text/html; charset=utf-8"
        for path in ["/file.zip", "/page.html", "/page"] { server[path] = page }
        await #expect(throws: DownloadFailure.unexpectedReply("The server sent a web page instead of the file.")) {
            try await self.transfer().run(self.request(), onEvent: { _ in })
        }
        for path in ["/page.html", "/page"] {
            _ = try await transfer().run(request(path), onEvent: { _ in })
            #expect(try written() == page.body)
        }
        #expect(try await transfer().probe(request("/page")).suggestedName == "page.html")
    }

    // MARK: Redirects and logins

    @Test func keepsCookiesFromOtherServers() async throws {
        let other = try TestHTTPServer()
        defer { other.stop() }
        let body = randomBody(500_000)
        other["/real.zip"] = .init(body)
        other["/real.zip"]?.bytesPerSecond = 100_000
        server["/file.zip"] = .init(Data())
        server["/file.zip"]?.redirect = other.url("/real.zip")
        let recorder = Recorder()
        let checkpoint = try await transfer().run(request(cookies: "session=1"), onEvent: recorder.add)
        #expect(try written() == body)
        #expect(checkpoint.finalURL == other.url("/real.zip"))
        #expect(recorder.connected.first?.suggestedName == "real.zip")
        #expect(server.requests.allSatisfy { $0["cookie"] == "session=1" })
        #expect(other.requests.count > 1)
        #expect(other.requests.allSatisfy { $0["cookie"] == nil && $0["range"] != nil })
    }

    @Test func asksTheFirstURLAgainWhenTheRedirectExpires() async throws {
        let body = randomBody(megabyte)
        var signed = TestHTTPServer.Resource(body)
        signed.bytesPerSecond = megabyte / 5
        // Works for the first request only.
        signed.refuse = { $0.rangeStart == 0 ? nil : 403 }
        server["/signed-1.zip"] = signed
        signed.refuse = nil
        server["/signed-2.zip"] = signed
        server["/file.zip"] = .init(Data())
        server["/file.zip"]?.redirect = server.url("/signed-1.zip")
        let server = server
        let transfer = transfer()
        let request = request()
        _ = try await transfer.run(request) { event in
            if case .connected = event { server["/file.zip"]?.redirect = server.url("/signed-2.zip") }
        }
        #expect(try written() == body)
        #expect(!server.requests(for: "/signed-2.zip").isEmpty)
    }

    @Test func logsInWithBasic() async throws {
        let body = randomBody(500_000)
        server["/file.zip"] = .init(body)
        server["/file.zip"]?.login = .init(user: "reader", password: "right", realm: "Staff files")
        let right = Credential(userName: "reader", password: "right")
        #expect(try await transfer().probe(request(credential: right)).totalBytes == 500_000)
        _ = try await transfer().run(request(credential: right), onEvent: { _ in })
        #expect(try written() == body)

        for credential in [nil, Credential(userName: "reader", password: "wrong")] {
            let before = server.requests.count
            await #expect(throws: DownloadFailure.loginRefused(realm: "Staff files")) {
                try await self.transfer().probe(self.request(credential: credential))
            }
            // Asked without the login, then at most once with it.
            #expect(server.requests.count - before <= 2)
            await #expect(throws: DownloadFailure.loginRefused(realm: "Staff files")) {
                try await self.transfer().run(self.request(credential: credential), onEvent: { _ in })
            }
        }
    }

    @Test func neverSendsTheLoginToAnotherServer() async throws {
        let other = try TestHTTPServer()
        defer { other.stop() }
        other["/file.zip"] = .init(randomBody(100))
        other["/file.zip"]?.login = .init(user: "reader", password: "right")
        server["/file.zip"] = .init(Data())
        server["/file.zip"]?.redirect = other.url("/file.zip")
        await #expect(throws: DownloadFailure.loginRefused(realm: "Files")) {
            try await self.transfer().run(self.request(credential: .init(userName: "reader", password: "right")), onEvent: { _ in })
        }
        #expect(!other.requests.isEmpty)
        #expect(other.requests.allSatisfy { $0["authorization"] == nil })
    }

    // MARK: Disk

    @Test func saysWhenTheDiskIsTooSmall() async throws {
        server["/file.zip"] = .init(randomBody(megabyte))
        await #expect(throws: DownloadFailure.diskFull(needed: Int64(megabyte), available: 5_000)) {
            try await self.transfer(freeSpace: { _ in 5_000 }).run(self.request(), onEvent: { _ in })
        }
        guard case .diskFull(needed: 7, let available) = PartFile.failure(ENOSPC, needed: 7, partFile) else {
            Issue.record("A full disk is reported as something else")
            return
        }
        #expect(available > 0)
    }

    @Test func saysWhenItCannotWrite() async throws {
        server["/file.zip"] = .init(randomBody(100))
        try FileManager.default.createDirectory(at: partFile, withIntermediateDirectories: true)
        do {
            _ = try await transfer().run(request(), onEvent: { _ in })
            Issue.record("Wrote into a folder")
        } catch DownloadFailure.cannotWrite {}
    }

    /// Otherwise the list of what is there could survive a power loss, but the data not.
    @Test func dataReachesTheDiskBeforeItsCheckpoint() async throws {
        let body = randomBody(3 * megabyte)
        server["/file.zip"] = .init(body)
        server["/file.zip"]?.bytesPerSecond = 500_000
        let recorder = Recorder()
        let partFile = partFile
        let synced = Mutex<[Data]>([])
        _ = try await transfer(sync: { file in
            try file.sync()
            let data = try Data(contentsOf: partFile)
            synced.withLock { $0.append(data) }
        }).run(request(), onEvent: recorder.add)
        let disks = synced.withLock { $0 }
        #expect(recorder.checkpoints.count >= 2)
        #expect(recorder.checkpoints.count == disks.count)
        for (checkpoint, disk) in zip(recorder.checkpoints, disks) {
            for segment in checkpoint.segments {
                let range = Int(segment.start)..<Int(segment.start + segment.received)
                #expect(disk[range] == body[range])
            }
        }
    }

    @Test func aFailingDiskStoresNoCheckpoint() async throws {
        server["/file.zip"] = .init(randomBody(megabyte))
        let recorder = Recorder()
        await #expect(throws: DownloadFailure.cannotWrite("Input/output error")) {
            try await self.transfer(sync: { _ in throw DownloadFailure.cannotWrite("Input/output error") }).run(self.request(), onEvent: recorder.add)
        }
        #expect(recorder.checkpoints.isEmpty)
    }

    // MARK: Speed and progress

    @Test func holdsTheSpeedLimit() async throws {
        let body = randomBody(600_000)
        server["/file.zip"] = .init(body)
        let limiter = SpeedLimiter()
        let request = request()
        await limiter.setLimit(400_000, for: request.id)
        let recorder = Recorder()
        let start = ContinuousClock.now
        _ = try await transfer(limiter: limiter).run(request, onEvent: recorder.add)
        #expect(try written() == body)
        #expect(ContinuousClock.now - start > .seconds(1.2))
        #expect(recorder.progress.last!.bytesPerSecond < 600_000)
    }

    @Test func reportsAtMostFourTimesASecond() async throws {
        let body = randomBody(3 * megabyte)
        server["/file.zip"] = .init(body)
        server["/file.zip"]?.bytesPerSecond = 500_000
        let recorder = Recorder()
        let start = ContinuousClock.now
        _ = try await transfer().run(request(), onEvent: recorder.add)
        let seconds = (ContinuousClock.now - start) / .seconds(1)
        // One more at the start and one at the end.
        #expect(Double(recorder.progress.count) <= seconds * 4 + 2)
        #expect(recorder.progress.count >= 3)
        #expect(Double(recorder.checkpoints.count) <= seconds + 2)
        #expect(recorder.checkpoints.count >= 2)
        #expect(recorder.progress.map(\.received) == recorder.progress.map(\.received).sorted())
        // Four connections at 0.5 MB a second each.
        #expect((200_000...2_600_000).contains(recorder.progress.last!.bytesPerSecond))
    }
}
