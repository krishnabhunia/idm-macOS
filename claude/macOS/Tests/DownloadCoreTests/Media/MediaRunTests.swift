import Foundation
import Synchronization
import Testing
@testable import DownloadCore

@Suite struct MediaRunTests {
    /// `count` pieces of transport stream; each begins with the TS sync byte and holds its own number.
    private func stream(_ count: Int = 20, size: Int = 1000) -> FakeMediaSite {
        let site = FakeMediaSite()
        for index in 0..<count { site.state.withLock { $0.files["/\(index).ts"] = piece(index, size) } }
        site.set("/v.m3u8", "#EXTM3U\n" + (0..<count).map { "#EXTINF:4,\n\($0).ts?token=\(UUID())\n" }.joined() + "#EXT-X-ENDLIST\n")
        return site
    }
    private func piece(_ index: Int, _ size: Int = 1000) -> Data { Data([0x47]) + Data(repeating: UInt8(index), count: size - 1) }
    private func whole(_ count: Int = 20, size: Int = 1000) -> Data { (0..<count).reduce(Data()) { $0 + piece($1, size) } }
    private func source(_ site: FakeMediaSite) -> MediaSource { .hls(video: site.url("/v.m3u8"), audio: nil) }

    @Test func fetchesAllPiecesInOrder() async throws {
        let site = stream(), folder = try MediaTestFolder(), limiter = CountingLimiter(), events = MediaEvents()
        // The first six pieces wait for each other. If a seventh were asked for meanwhile, the highest count would be seven.
        site.state.withLock {
            $0.onRequest = { [unowned site] url in
                guard let number = Int(url.deletingPathExtension().lastPathComponent), number < 6 else { return }
                while site.state.withLock({ $0.mostRunning }) < 6 { try await Task.sleep(for: .milliseconds(1)) }
            }
        }
        let request = mediaRequest(source(site), container: "ts", in: folder)
        let file = try await MediaFetcher(site: site, limiter: limiter).run(request, onEvent: events.handler)

        #expect(file.lastPathComponent == "Lecture 1.5.ts")
        #expect(try Data(contentsOf: file) == whole())
        #expect(site.state.withLock { $0.mostRunning } == 6)
        #expect(limiter.bytes.withLock { $0 } == 20_000)
        #expect(events.plans.first?.videoPieces == 20)
        #expect(events.plans.last?.videoPiecesDone == 20)
        #expect(events.received.last == 20_000)
        #expect(events.totals.last == 20_000)
        #expect(!FileManager.default.fileExists(atPath: folder.work.path))
    }

    @Test func neverOverwritesAFile() async throws {
        let site = stream(2), folder = try MediaTestFolder()
        try Data("mine".utf8).write(to: folder.file("a.ts"))
        try Data("mine".utf8).write(to: folder.file("a (2).ts"))
        // An extension in the wished name is replaced, not doubled.
        let request = mediaRequest(source(site), container: "ts", in: folder, name: "a.mp4")
        #expect(try await MediaFetcher(site: site).run(request) { _ in }.lastPathComponent == "a (3).ts")
        #expect(try Data(contentsOf: folder.file("a.ts")) == Data("mine".utf8))
    }

    @Test func temporaryTroubleIsTriedAgain() async throws {
        let site = stream(4), folder = try MediaTestFolder()
        site.state.withLock {
            $0.troubles["/v.m3u8"] = [.error(.timedOut)]
            $0.troubles["/1.ts"] = [.status(503), .error(.networkConnectionLost), .half, .half, .status(429)]
        }
        let events = MediaEvents()
        let file = try await MediaFetcher(site: site).run(mediaRequest(source(site), container: "ts", in: folder), onEvent: events.handler)
        #expect(try Data(contentsOf: file) == whole(4))
        #expect(site.count("/1.ts") == 6)
        #expect(events.received.last == 4000)
    }

    @Test(arguments: [(FakeMediaSite.Trouble.half, DownloadFailure.unexpectedReply("A piece of the stream arrived incomplete.")),
                      (.status(500), .serverError(status: 500))])
    func givesUpAfterFiveMoreTries(trouble: FakeMediaSite.Trouble, failure: DownloadFailure) async throws {
        let site = stream(4), folder = try MediaTestFolder()
        site.state.withLock { $0.troubles["/2.ts"] = Array(repeating: trouble, count: 20) }
        await #expect(throws: failure) {
            try await MediaFetcher(site: site).run(mediaRequest(source(site), container: "ts", in: folder)) { _ in }
        }
        #expect(site.count("/2.ts") == 6)
        #expect(!folder.workNames.contains("video-2"))
    }

    @Test func anExpiredAddressIsNotTriedAgain() async throws {
        let site = stream(4), folder = try MediaTestFolder()
        site.state.withLock { $0.troubles["/0.ts"] = [.status(403)] }
        await #expect(throws: DownloadFailure.forbidden) {
            try await MediaFetcher(site: site).run(mediaRequest(source(site), container: "ts", in: folder)) { _ in }
        }
        #expect(site.count("/0.ts") == 1)
    }

    @Test func pausingKeepsFinishedPieces() async throws {
        let site = stream(), folder = try MediaTestFolder()
        let request = mediaRequest(source(site), container: "ts", in: folder)
        // Pieces from number 10 on hang, as with a server that went away.
        let (reached, signal) = AsyncStream.makeStream(of: Void.self)
        let hanging = Mutex(0)
        site.state.withLock {
            $0.onRequest = { url in
                guard let number = Int(url.deletingPathExtension().lastPathComponent), number >= 10 else { return }
                if hanging.withLock({ $0 += 1; return $0 == 6 }) { signal.yield() }
                try await Task.sleep(for: .seconds(60))
            }
        }
        let task = Task { try await MediaFetcher(site: site).run(request) { _ in } }
        for await _ in reached { break }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect((0..<10).allSatisfy { folder.workNames.contains("video-\($0)") })

        // The address has new tokens now, which does not matter.
        let again = stream()
        let events = MediaEvents()
        let file = try await MediaFetcher(site: again).run(request, onEvent: events.handler)
        #expect(try Data(contentsOf: file) == whole())
        #expect((0..<10).allSatisfy { again.count("/\($0).ts") == 0 })
        #expect(again.count("/10.ts") == 1)
        #expect(events.plans.first?.videoPiecesDone == 10)
        #expect(events.received.first == 10_000)
    }

    @Test func piecesOfAnotherStreamAreThrownAway() async throws {
        let site = stream(3), folder = try MediaTestFolder()
        site.state.withLock { $0.troubles["/2.ts"] = [.status(404)] }
        let request = mediaRequest(source(site), container: "ts", in: folder)
        await #expect(throws: DownloadFailure.notFound) { try await MediaFetcher(site: site).run(request) { _ in } }
        let other = stream(5)
        let file = try await MediaFetcher(site: other).run(request) { _ in }
        #expect(try Data(contentsOf: file) == whole(5))
        #expect(other.count("/0.ts") == 1)
    }

    private func separate() -> FakeMediaSite {
        let site = stream(3)
        for index in 0..<3 { site.set("/\(index).aac", "ID3\u{4}\0\0\0\0\0\u{2}xxsound\(index)") }
        site.set("/a.m3u8", "#EXTM3U\n" + (0..<3).map { "#EXTINF:4,\n\($0).aac\n" }.joined() + "#EXT-X-ENDLIST\n")
        return site
    }
    private func both(_ site: FakeMediaSite) -> MediaSource { .hls(video: site.url("/v.m3u8"), audio: site.url("/a.m3u8")) }

    @Test func joinsPictureAndSound() async throws {
        let site = separate(), folder = try MediaTestFolder(), events = MediaEvents()
        let first = FakeJoiner(["mp4"]), second = FakeJoiner(["ts"])
        let file = try await MediaFetcher(site: site, joiners: [first, second])
            .run(mediaRequest(both(site), container: "mp4", in: folder), onEvent: events.handler)
        #expect(file.lastPathComponent == "Lecture 1.5.mp4")
        #expect(first.joined.withLock { $0 }.isEmpty)
        #expect(second.joined.withLock { $0 } == ["whole-video.ts+whole-audio.aac"])
        // The tags between the pieces of sound are gone.
        #expect(try Data(contentsOf: file) == whole(3) + Data("sound0sound1sound2".utf8))
        #expect(events.plans.last?.audioPiecesDone == 3)
    }

    @Test func saysWhatIsMissingBeforeFetchingAnything() async throws {
        let site = separate(), folder = try MediaTestFolder()
        await #expect {
            try await MediaFetcher(site: site, joiners: [FakeJoiner(["mp4"])])
                .run(mediaRequest(both(site), container: "mp4", in: folder)) { _ in }
        } throws: { error in
            guard case DownloadFailure.joiningFailed(let text) = error else { return false }
            return text.contains("FFmpeg") && text.contains("Homebrew")
        }
        #expect(site.count("/0.ts") == 0)
    }

    @Test func aFailedJoinDoesNotFetchAgain() async throws {
        let site = separate(), folder = try MediaTestFolder()
        let request = mediaRequest(both(site), container: "mp4", in: folder)
        let failure = DownloadFailure.joiningFailed("Invalid data")
        await #expect(throws: failure) {
            try await MediaFetcher(site: site, joiners: [FakeJoiner(["ts"], failure: failure)]).run(request) { _ in }
        }
        #expect(folder.workNames == ["pieces.json", "whole-audio.aac", "whole-video.ts"])
        let events = MediaEvents()
        _ = try await MediaFetcher(site: site, joiners: [FakeJoiner(["ts"])]).run(request, onEvent: events.handler)
        #expect(site.count("/0.ts") == 1)
        #expect(events.plans.first?.fraction == 1)
    }

    @Test func aTransportStreamNobodyCanConvertIsKeptAsItIs() async throws {
        for joiners in [[], [FakeJoiner(["ts"], failure: .joiningFailed("no"))]] {
            let site = stream(2), folder = try MediaTestFolder()
            let file = try await MediaFetcher(site: site, joiners: joiners)
                .run(mediaRequest(source(site), container: "mp4", in: folder)) { _ in }
            #expect(file.pathExtension == "ts")
            #expect(try Data(contentsOf: file) == whole(2))
        }
    }

    @Test func cookiesGoOnlyToTheSiteOfTheStream() async throws {
        let site = stream(1), folder = try MediaTestFolder()
        site.state.withLock { $0.files["/far.ts"] = piece(9) }
        site.set("/v.m3u8", "#EXTM3U\n#EXTINF:4,\n0.ts\n#EXTINF:4,\nhttps://cdn.example.net/far.ts\n#EXT-X-ENDLIST\n")
        let request = mediaRequest(source(site), container: "ts", in: folder, context: RequestContext(cookies: "session=1"))
        _ = try await MediaFetcher(site: site).run(request) { _ in }
        #expect(site.headers("/0.ts")["Cookie"] == "session=1")
        #expect(site.headers("/far.ts")["Cookie"] == nil)
    }

    @Test func byteRangesMustBeHonoured() async throws {
        let site = FakeMediaSite(files: ["/all.ts": whole(3)]), folder = try MediaTestFolder()
        site.set("/v.m3u8", "#EXTM3U\n#EXT-X-BYTERANGE:1000@1000\n#EXTINF:4,\nall.ts\n#EXT-X-BYTERANGE:1000\n#EXTINF:4,\nall.ts\n#EXT-X-ENDLIST\n")
        let request = mediaRequest(source(site), container: "ts", in: folder)
        #expect(try await Data(contentsOf: MediaFetcher(site: site).run(request) { _ in }) == piece(1) + piece(2))
        site.state.withLock { $0.ignoresRanges = true }
        await #expect(throws: MediaReader.noRanges) { try await MediaFetcher(site: site).run(request) { _ in } }
    }

    @Test func largeFilesAreFetchedInParts() async throws {
        // The pattern does not fit the length of a part, so parts in the wrong order would show.
        let pattern = Data((0..<100_003).map { UInt8(truncatingIfNeeded: $0 / 7) })
        let data = (0..<200).reduce(into: Data()) { data, _ in data.append(pattern) }.prefix(20_000_000)
        let site = FakeMediaSite(files: ["/clip.mp4": data]), folder = try MediaTestFolder()
        let request = mediaRequest(.file(site.url("/clip.mp4")), container: "mp4", in: folder)
        let events = MediaEvents()
        let file = try await MediaFetcher(site: site, joiners: [FakeJoiner(["mp4"])]).run(request, onEvent: events.handler)
        #expect(file.lastPathComponent == "Lecture 1.5.mp4")
        #expect(try Data(contentsOf: file) == data)
        #expect(events.plans.last?.videoPieces == 3)
        #expect(events.totals.first == 20_000_000)

        site.state.withLock { $0.ignoresRanges = true }
        #expect(try await Data(contentsOf: MediaFetcher(site: site).run(request) { _ in }) == data)
    }

    @Test func protectedAndLiveStreamsAreRefused() async throws {
        let site = stream(1), folder = try MediaTestFolder()
        let request = mediaRequest(source(site), container: "ts", in: folder)
        site.set("/v.m3u8", "#EXTM3U\n#EXT-X-KEY:METHOD=SAMPLE-AES,URI=\"skd://a\"\n#EXTINF:4,\n0.ts\n#EXT-X-ENDLIST\n")
        await #expect(throws: DownloadFailure.protectedMedia) { try await MediaFetcher(site: site).run(request) { _ in } }
        site.set("/v.m3u8", "#EXTM3U\n#EXTINF:4,\n0.ts\n")
        await #expect(throws: DownloadFailure.unsupportedMedia("This stream is live and has no end.")) {
            try await MediaFetcher(site: site).run(request) { _ in }
        }
    }

    @Test func aFolderThatCannotBeWrittenIsReported() async throws {
        let site = stream(1), folder = try MediaTestFolder()
        try Data().write(to: folder.file("file"))
        var request = mediaRequest(source(site), container: "ts", in: folder)
        request.workFolder = folder.file("file").appendingPathComponent("work")
        await #expect {
            try await MediaFetcher(site: site).run(request) { _ in }
        } throws: { if case DownloadFailure.cannotWrite = $0 { true } else { false } }
    }
}
