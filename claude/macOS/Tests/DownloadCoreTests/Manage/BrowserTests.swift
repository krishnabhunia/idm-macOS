import Foundation
import Testing
@testable import DownloadCore

@MainActor
@Suite struct BrowserTests {
    private func offer(_ bench: Bench, _ name: String, size: Int64? = 2_000_000, mime: String? = nil, page: URL? = nil, asked: Bool = false) async -> DeclineReason? {
        await bench.manager.offer(CapturedDownload(url: bench.url(name), fileName: name, mimeType: mime, size: size, userAgent: "Test",
                                                   cookies: "session=1", page: page, askedByUser: asked), browser: "Chrome")
    }
    private func serve(_ bench: Bench, _ name: String, size: Int64? = 2_000_000, type: String? = nil) {
        bench.transfer.answer(bench.address(name), .success(FakeTransfer.file(bench.address(name), size: size, type: type)))
    }

    @Test func takesADownloadWithTheCookiesOfTheBrowser() async {
        let bench = Bench(asks: true)
        serve(bench, "a.zip")
        #expect(await offer(bench, "a.zip") == nil)
        #expect(bench.asked.first?.origin == .browser("Chrome"))
        #expect(bench.asked.first?.isChecking == false)
        #expect(bench.asked.first?.totalBytes == 2_000_000)
        #expect(bench.transfer.probes.count == 1, "the server is not asked twice")
        #expect(bench.transfer.probes[0].context.cookies == "session=1")
        await bench.until("fetches", { bench.transfer.runs.count == 1 })
    }

    @Test func settingsDecideWhatStaysInTheBrowser() async {
        let bench = Bench(asks: true)
        for name in ["a.xyz", "small.zip", "a.zip", "b.zip"] { serve(bench, name) }
        #expect(await offer(bench, "a.xyz") == .leftToBrowser)
        #expect(await offer(bench, "small.zip", size: 999_999) == .leftToBrowser)
        bench.manager.settings.neverCaptureFrom = ["*.example.edu", "example.org/private/*"]
        #expect(await offer(bench, "a.zip", page: URL(string: "https://www.example.edu/")) == .leftToBrowser)
        #expect(await offer(bench, "a.zip") == nil)
        bench.manager.settings.capturesCategoryTypes = false
        #expect(await offer(bench, "b.zip") == .leftToBrowser)
        #expect(bench.transfer.probes.count == 1)
    }

    @Test func askingInTheMenuSkipsTheFilters() async {
        let bench = Bench(asks: true)
        serve(bench, "tiny.xyz", size: 10)
        #expect(await offer(bench, "tiny.xyz", size: 10, asked: true) == nil)
        #expect(bench.manager.pending.count == 1)
    }

    @Test func aSizeFoundLaterStillCounts() async {
        let bench = Bench(asks: true)
        serve(bench, "a.zip", size: 10)
        #expect(await offer(bench, "a.zip", size: nil) == .leftToBrowser)
    }

    @Test(arguments: ["blob:https://example.org/1234", "data:text/plain,hello", "ftp://example.org/a.zip"])
    func onlyTheBrowserCanFetchThese(_ url: String) async {
        let bench = Bench()
        let download = CapturedDownload(url: URL(string: url)!, fileName: "a.zip", askedByUser: true)
        #expect(await bench.manager.offer(download, browser: "Chrome") == .onlyBrowserCanFetch)
        #expect(bench.transfer.probes.isEmpty)
    }

    @Test func aPageInsteadOfTheFileIsRefused() async {
        let bench = Bench()
        serve(bench, "a.zip", size: nil, type: "text/html; charset=utf-8")
        #expect(await offer(bench, "a.zip") == .onlyBrowserCanFetch)
        serve(bench, "b.zip", size: 1_500_000)
        #expect(await offer(bench, "b.zip") == .onlyBrowserCanFetch)
        bench.transfer.answer(bench.address("c.zip"), .failure(.forbidden))
        #expect(await offer(bench, "c.zip") == .onlyBrowserCanFetch)
        #expect(bench.manager.items.isEmpty && bench.manager.pending.isEmpty)
    }

    @Test func aSavedPageIsFineWhenTheBrowserGotOneToo() async {
        let bench = Bench(asks: true)
        serve(bench, "page.html", type: "text/html")
        #expect(await offer(bench, "page.html", mime: "text/html", asked: true) == nil)
    }

    @Test func aSlowServerIsLeftToTheBrowser() async {
        let bench = Bench()
        bench.manager.offerTimeout = .milliseconds(20)
        bench.transfer.delay(bench.address("a.zip"), milliseconds: 60_000)
        #expect(await offer(bench, "a.zip") == .onlyBrowserCanFetch)
    }

    @Test func aNewURLForAnExpiredDownloadIsPickedUp() async {
        let bench = Bench(asks: true)
        bench.manager.settings.showsFileInfo = false
        let id = bench.add("a.zip")[0]
        await bench.receive("a.zip", 470)
        await bench.fail("a.zip", .forbidden)
        serve(bench, "new", size: 1000)
        let download = CapturedDownload(url: bench.url("new"), fileName: "a.zip", size: 1000, userAgent: "Test")
        #expect(await bench.manager.offer(download, browser: "Chrome") == nil)
        #expect(bench.asked.isEmpty && bench.manager.items.count == 1)
        await bench.untilRunning("new")
        #expect(bench.manager.item(id)?.receivedBytes == 470)
        #expect(bench.transfer.runs.last?.checkpoint?.receivedBytes == 470)
    }

    /// An expired download from the page `/course`.
    private func expired(_ bench: Bench, _ name: String, received: Int64 = 0) async -> UUID {
        bench.manager.settings.showsFileInfo = false
        // Refused at the first try, its size stays unknown.
        if received == 0 { bench.transfer.answer(bench.address(name), .failure(.forbidden)) }
        let entry = bench.manager.batchEntry(for: bench.url(name))
        let id = bench.manager.addBatch([entry], folder: nil, categoryID: nil, start: .now, context: .init(sourcePage: bench.url("course")))[0]
        if received > 0 {
            await bench.receive(name, received)
            await bench.fail(name, .forbidden)
        }
        await bench.until("expired", { bench.state(id) == .urlExpired })
        bench.manager.settings.showsFileInfo = true
        return id
    }

    @Test func anotherFileOfTheSamePageIsANewDownload() async {
        let bench = Bench()
        let id = await expired(bench, "slides-01.zip")
        #expect(await offer(bench, "data.zip", page: bench.url("course")) == .onlyBrowserCanFetch, "the size does not agree")
        serve(bench, "data.zip")
        #expect(await offer(bench, "data.zip", page: bench.url("course")) == nil)
        #expect(bench.asked.map(\.fileName) == ["data.zip"])
        #expect(bench.state(id) == .urlExpired)
        #expect(bench.manager.item(id)?.url == bench.url("slides-01.zip"))
    }

    @Test func aRenamedFileOfTheSamePageGoesOn() async {
        let bench = Bench()
        let id = await expired(bench, "slides-01.zip", received: 470)
        serve(bench, "x1y2.zip", size: 1000)
        #expect(await offer(bench, "x1y2.zip", size: 1000, page: bench.url("course")) == nil)
        #expect(bench.asked.isEmpty)
        #expect(bench.manager.item(id)?.url == bench.url("x1y2.zip"))
    }

    @Test(arguments: [Int64(0), 470]) func anotherSiteCannotTakeOverAnExpiredDownload(_ received: Int64) async {
        let bench = Bench()
        let id = await expired(bench, "a.zip", received: received)
        let evil = "http://evil.example.net/a.zip"
        bench.transfer.answer(evil, .success(FakeTransfer.file(evil, size: 1000, etag: "\"other\"")))
        bench.manager.settings.smallestCaptureMB = 0
        let download = CapturedDownload(url: URL(string: evil)!, fileName: "a.zip", size: 1000, page: URL(string: "http://evil.example.net/"))
        #expect(await bench.manager.offer(download, browser: "Chrome") == nil)
        #expect(bench.asked.count == 1)
        #expect(bench.manager.item(id)?.url == bench.url("a.zip"))
        #expect(bench.state(id) == .urlExpired)
    }

    @Test func aPausedDownloadIsRefreshedOnlyWhileTheUserAsksForIt() async {
        let bench = Bench()
        let id = bench.add("a.zip")[0]
        await bench.receive("a.zip", 470)
        bench.manager.pause([id])
        bench.manager.settings.showsFileInfo = true
        serve(bench, "new", size: 1000)
        serve(bench, "newer", size: 1000)
        func offer(_ url: String) async -> DeclineReason? {
            await bench.manager.offer(CapturedDownload(url: bench.url(url), fileName: "a.zip", size: 1000, askedByUser: true), browser: "Chrome")
        }
        #expect(await offer("new") == nil)
        #expect(bench.asked.count == 1)
        bench.manager.awaitsNewURL = id
        #expect(await offer("newer") == nil)
        #expect(bench.asked.count == 1)
        #expect(bench.manager.item(id)?.url == bench.url("newer"))
        await bench.untilRunning("newer")
        #expect(bench.transfer.runs.last?.checkpoint?.receivedBytes == 470)
    }

    @Test func theBrowsersCookiesHelpAQuestionThatFailed() async throws {
        let bench = Bench(asks: true)
        bench.transfer.answer(bench.address("a.zip"), .failure(.forbidden))
        let first = await bench.manager.propose(bench.url("a.zip"))
        #expect(first.problem == .forbidden)
        #expect(await offer(bench, "a.zip") == .onlyBrowserCanFetch, "the app cannot fetch it either")
        serve(bench, "a.zip")
        #expect(await offer(bench, "a.zip") == nil)
        let open = try #require(bench.manager.pending.first)
        #expect(bench.manager.pending.count == 1 && open.id == first.id)
        #expect(open.problem == nil && open.totalBytes == 2_000_000)
        #expect(open.context.cookies == "session=1")
        #expect(open.origin == .browser("Chrome"))
        #expect(bench.asked.last?.id == first.id)
        await bench.until("fetches", { bench.transfer.runs.count == 1 })
        #expect(bench.transfer.runs[0].context.cookies == "session=1")
    }

    @Test(arguments: [true, false]) func aDoubleClickIsOneDownload(_ asks: Bool) async {
        let bench = Bench(asks: asks)
        serve(bench, "a.zip")
        bench.transfer.delay(bench.address("a.zip"), milliseconds: 30)
        async let first = offer(bench, "a.zip")
        async let second = offer(bench, "a.zip")
        let answers = await [first, second]
        #expect(answers == [nil, nil])
        #expect(bench.manager.pending.count == (asks ? 1 : 0))
        #expect(bench.manager.items.count == (asks ? 0 : 1))
        #expect(bench.asked.allSatisfy { $0.duplicateOf == nil })
        await bench.until("fetches", { bench.transfer.runs.count == 1 })
        #expect(await offer(bench, "a.zip") == nil)
        await bench.settle()
        #expect(bench.transfer.runs.count == 1)
        #expect(bench.manager.pending.count + bench.manager.items.count == 1)
    }

    @Test func theSameFileLaterIsAskedAbout() async {
        let bench = Bench()
        serve(bench, "a.zip")
        #expect(await offer(bench, "a.zip") == nil)
        bench.clock.now += 60
        #expect(await offer(bench, "a.zip") == nil)
        #expect(bench.asked.first?.duplicateOf == bench.manager.items[0].id)
    }

    @Test func theTypeCountsWhenTheBrowserKnowsNoName() async {
        let bench = Bench(asks: true)
        serve(bench, "download?id=3", type: "application/zip")
        let download = CapturedDownload(url: bench.url("download?id=3"), mimeType: "application/zip", size: 2_000_000)
        #expect(await bench.manager.offer(download, browser: "Firefox") == nil)
    }

    @Test func alwaysOpeningTheOldFileNeverLosesADownload() async throws {
        let bench = Bench()
        serve(bench, "a.zip")
        bench.add("a.zip")
        await bench.finish("a.zip")
        bench.clock.now += 60
        bench.manager.settings.duplicateChoice = .openExisting
        try FileManager.default.removeItem(at: bench.manager.items[0].fileURL)
        #expect(await offer(bench, "a.zip") == nil)
        #expect(bench.asked.count == 1 && bench.system.opened.isEmpty)
    }

    @Test func captureRulesComeFromSettings() {
        let bench = Bench()
        bench.manager.settings.smallestCaptureMB = 3
        bench.manager.settings.neverCaptureFrom = ["example.org"]
        bench.manager.settings.showsVideoButton = false
        let rules = bench.manager.captureRules
        #expect(rules.captures)
        #expect(rules.fileTypes.contains("zip") && rules.fileTypes.contains("mp4"))
        #expect(rules.smallestBytes == 3_000_000)
        #expect(rules.excludedSites == ["example.org"])
        #expect(!rules.showsVideoButton)
    }

    // MARK: Video and audio

    @Test func foundMediaIsListedOnceNewestFirst() async {
        let bench = Bench()
        let inner = MediaVariant(id: "1", label: "720p", container: "mp4", source: .hls(video: bench.url("inner.m3u8"), audio: nil))
        bench.media.set(FoundMedia(title: "One", variants: [inner]), for: bench.url("1.m3u8"))
        let first = await bench.manager.report(MediaReport(url: bench.url("1.m3u8"), title: "One"))
        await bench.manager.report(MediaReport(url: bench.url("2.m3u8"), title: "Two"))
        let again = await bench.manager.report(MediaReport(url: bench.url("1.m3u8"), title: "One"))
        let part = await bench.manager.report(MediaReport(url: bench.url("inner.m3u8"), title: "One"))
        #expect(first?.id == again?.id && first?.id == part?.id)
        #expect(bench.manager.foundMedia.map(\.title) == ["Two", "One"])
        #expect(bench.media.inspected.count == 2)
        for number in 0..<60 { _ = await bench.manager.report(MediaReport(url: bench.url("m\(number)"), title: "\(number)")) }
        #expect(bench.manager.foundMedia.count == 50)
        #expect(bench.manager.foundMedia.first?.title == "59")
        bench.manager.clearFoundMedia()
        #expect(bench.manager.foundMedia.isEmpty)
    }

    @Test func aStreamIsLookedAtAgainWhenItMayHaveChanged() async throws {
        let bench = Bench()
        let url = bench.url("live.m3u8")
        func report(_ url: URL, _ cookies: String) async -> FoundMedia? { await bench.manager.report(MediaReport(url: url, title: "Talk", cookies: cookies)) }
        let quality = MediaVariant(id: "1", label: "720p", container: "mp4", source: .hls(video: bench.url("720.m3u8"), audio: nil))
        bench.media.set(FoundMedia(title: "Talk", problem: .live, parts: [bench.url("words.m3u8")]), for: url)
        let live = try #require(await report(url, "a=1"))
        #expect(await report(bench.url("words.m3u8"), "a=1") == live)
        // The recording of the broadcast is now at the same address.
        bench.media.set(FoundMedia(title: "Talk", context: .init(cookies: "a=1"), variants: [quality]), for: url)
        let ended = try #require(await report(url, "a=1"))
        #expect(ended.id == live.id && ended.problem == nil && ended.variants == [quality])
        #expect(await report(url, "a=1") == ended)
        #expect(bench.media.inspected == [url, url])
        // The site has a new session.
        bench.media.set(FoundMedia(title: "Talk", context: .init(cookies: "a=2"), variants: [quality]), for: url)
        #expect(await report(url, "a=2")?.context.cookies == "a=2")
        #expect(bench.manager.foundMedia.map(\.id) == [live.id])
    }

    @Test func anOrdinaryVideoFileIsAnOrdinaryDownload() async throws {
        let bench = Bench(asks: true)
        let variant = MediaVariant(id: "a", label: "256 kbps", container: "mp3", source: .file(bench.url("audio?id=1")))
        bench.media.set(FoundMedia(title: "Dawn chorus", context: .init(cookies: "c=1"), variants: [variant]), for: bench.url("audio?id=1"))
        let found = try #require(await bench.manager.report(MediaReport(url: bench.url("audio?id=1"), title: "Dawn chorus")))
        await bench.manager.proposeMedia(found.id, variantID: "a")
        let pending = try #require(bench.manager.pending.first)
        #expect(pending.media == nil)
        #expect(pending.origin == .media)
        #expect(pending.fileName == "Dawn chorus.mp3")
        #expect(bench.manager.category(pending.categoryID)?.name == "Music")
        #expect(bench.transfer.probes.first?.context.cookies == "c=1")
    }

    @Test func otherQualitiesOfOneManifestAreNotDuplicates() async throws {
        let bench = Bench()
        let manifest = bench.url("a.mpd")
        let variants = ["v1", "v2"].map { MediaVariant(id: $0, label: $0, container: "mp4", source: .dash(manifest: manifest, videoID: $0, audioID: nil)) }
        bench.media.set(FoundMedia(title: "Film", variants: variants), for: manifest)
        let found = try #require(await bench.manager.report(MediaReport(url: manifest, title: "Film")))
        await bench.manager.proposeMedia(found.id, variantID: "v1")
        await bench.manager.proposeMedia(found.id, variantID: "v2")
        #expect(bench.asked.isEmpty)
        #expect(bench.manager.items.count == 2)
        await bench.manager.proposeMedia(found.id, variantID: "v1")
        #expect(bench.asked.first?.duplicateOf == bench.manager.items[0].id)
    }

    /// They have the same size, come from the same page, and often from different servers.
    @Test(arguments: [("https://s2.example.net/movie.part2.rar", "\"2\""), ("https://example.org/movie.part2.rar", nil)] as [(String, String?)])
    func anotherPartOfAnArchiveNeverContinuesAnExpiredOne(second: String, etag: String?) async throws {
        let bench = Bench(asks: true)
        bench.manager.settings.smallestCaptureMB = 0
        let page = bench.url("course"), first = bench.address("movie.part1.rar")
        bench.transfer.answer(first, .success(FakeTransfer.file(first, etag: etag == nil ? nil : "\"1\"")))
        bench.transfer.answer(second, .success(FakeTransfer.file(second, etag: etag)))
        let id = bench.manager.addBatch([bench.manager.batchEntry(for: bench.url("movie.part1.rar"))], folder: nil, categoryID: nil,
                                        start: .now, context: .init(sourcePage: page))[0]
        await bench.receive("movie.part1.rar", 470)
        await bench.fail("movie.part1.rar", .forbidden)
        #expect(bench.state(id) == .urlExpired)
        let part2 = CapturedDownload(url: try #require(URL(string: second)), fileName: "movie.part2.rar", size: 1000, page: page)
        #expect(await bench.manager.offer(part2, browser: "Chrome") == nil)
        #expect(bench.asked.count == 1)
        #expect(bench.manager.item(id)?.url == bench.url("movie.part1.rar"))
        #expect(bench.state(id) == .urlExpired)
    }
}
