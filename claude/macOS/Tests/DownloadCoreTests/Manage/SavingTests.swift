import Foundation
import Testing
@testable import DownloadCore

@MainActor
@Suite struct SavingTests {
    private func stateFile(_ bench: Bench) -> URL { bench.folder.appendingPathComponent("state.json") }

    @Test func everythingComesBackAndActiveFilesGoOn() async throws {
        let bench = Bench()
        let night = bench.manager.addQueue(named: "Night queue")
        bench.manager.settings.connections = 3
        try bench.manager.save(SiteLogin(pattern: "elsewhere.example", userName: "reader"), password: "secret")
        bench.manager.save(DownloadCategory(name: "Images", fileTypes: ["png"], folder: bench.downloads))
        let ids = bench.add("a.zip", "b.zip")
        let queued = bench.add("n.zip", to: night)[0]
        await bench.receive("a.zip", 400)
        await bench.untilRunning("b.zip")
        bench.manager.pause([ids[1]])
        await bench.relaunch()
        #expect(bench.manager.queues.map(\.name) == ["Main queue", "Night queue"])
        #expect(bench.manager.settings.connections == 3)
        #expect(bench.manager.logins.map(\.userName) == ["reader"])
        #expect(bench.manager.categories.count == 6)
        #expect(bench.state(ids[1]) == .paused)
        #expect(bench.state(queued) == .notStarted)
        await bench.untilRunning("a.zip")
        #expect(bench.transfer.runs.last?.checkpoint?.receivedBytes == 400)
        #expect(bench.events(of: ids[0]).isEmpty, "no window opens after a relaunch")
        await bench.finish("a.zip")
        #expect(bench.fileExists("Compressed/a.zip"))
    }

    @Test func cookiesAndPasswordsAreNeverWritten() async throws {
        let bench = Bench()
        try bench.manager.save(SiteLogin(pattern: "example.org", userName: "reader"), password: "hush-1")
        await bench.manager.propose(URL(string: "https://me:hush-2@example.org/a.zip")!, context: .init(cookies: "hush-3"))
        bench.manager.provideLogin(Credential(userName: "me", password: "hush-4"), for: bench.manager.items[0].id, saves: false)
        await bench.manager.shutdown()
        let text = try String(contentsOf: stateFile(bench), encoding: .utf8)
        #expect(text.contains("a.zip"))
        #expect(!text.contains("hush"))
    }

    @Test func runningQueuesStayRunning() async {
        let bench = Bench()
        let night = bench.manager.addQueue(named: "Night queue")
        let empty = bench.manager.addQueue(named: "Empty")
        bench.add("a.zip", to: night)
        bench.manager.startQueue(night)
        bench.manager.startQueue(empty)
        bench.manager.stopQueue(DownloadQueue.mainID)
        await bench.relaunch()
        #expect(bench.manager.queues.map(\.isRunning) == [false, true, false])
        await bench.untilRunning("a.zip")
    }

    @Test func aFileStartedByHandInAStoppedQueueGoesOn() async {
        let bench = Bench()
        let night = bench.manager.addQueue(named: "Night queue")
        let id = bench.add("a.zip", to: night)[0]
        bench.manager.resume([id])
        await bench.untilRunning("a.zip")
        await bench.relaunch()
        await bench.untilRunning("a.zip")
        #expect(bench.manager.queue(night)?.isRunning == false)
    }

    @Test func aDamagedFileIsKeptAside() async throws {
        let bench = Bench()
        try FileManager.default.createDirectory(at: bench.folder, withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: stateFile(bench))
        await bench.manager.start()
        #expect(bench.manager.items.isEmpty)
        #expect(bench.manager.queues.count == 1)
        let files = try FileManager.default.contentsOfDirectory(atPath: bench.folder.path)
        let damaged = try #require(files.first { $0.hasPrefix("state-damaged-2026-12-02") })
        #expect(!damaged.contains(":"))
        #expect(try Data(contentsOf: bench.folder.appendingPathComponent(damaged)) == Data("{ not json".utf8))
    }

    @Test func changesAreSavedAfterAMoment() async {
        let bench = Bench()
        bench.manager.addQueue(named: "Night queue")
        #expect(!FileManager.default.fileExists(atPath: stateFile(bench).path))
        await bench.until("saved", { FileManager.default.fileExists(atPath: self.stateFile(bench).path) })
    }

    @Test func leftoverDataIsDeletedAtLaunch() async throws {
        let bench = Bench(asks: true)
        await bench.manager.propose(bench.url("a.zip"))
        await bench.receive("a.zip", 100)
        await bench.manager.shutdown()
        let parts = bench.manager.partsFolder
        #expect(try FileManager.default.contentsOfDirectory(atPath: parts.path).isEmpty)
        try Data(count: 5).write(to: parts.appendingPathComponent("\(UUID()).part"))
        await bench.relaunch()
        #expect(try FileManager.default.contentsOfDirectory(atPath: parts.path).isEmpty)
        #expect(bench.manager.pending.isEmpty)
    }

    @Test func replacingSurvivesARelaunch() async throws {
        let bench = Bench()
        let old = bench.add("a.pdf")[0]
        await bench.finish("a.pdf")
        bench.manager.settings.duplicateChoice = .replace
        let new = await bench.manager.propose(bench.url("a.pdf")).id
        await bench.until("runs", { bench.state(new) == .downloading && bench.transfer.isRunning(bench.address("a.pdf")) })
        await bench.relaunch()
        await bench.until("runs", { bench.state(new) == .downloading && bench.transfer.isRunning(bench.address("a.pdf")) })
        bench.transfer.finish(bench.address("a.pdf"))
        await bench.until("finished", { bench.state(new) == .finished })
        #expect(bench.manager.item(old) == nil)
        #expect(bench.system.trashed == ["a.pdf"])
    }

    @Test func aFileThatCannotBeResumedStartsAgainAfterARelaunch() async {
        let bench = Bench()
        bench.transfer.answer(bench.address("a.zip"), .success(FakeTransfer.file(bench.address("a.zip"), resumes: false)))
        bench.add("a.zip")
        await bench.receive("a.zip", 400)
        await bench.relaunch()
        await bench.untilRunning("a.zip")
        #expect(bench.transfer.runs.last?.checkpoint == nil)
        #expect(bench.manager.items[0].receivedBytes == 0)
    }

    // MARK: Damaged and unanswered

    private func files(_ folder: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
    private func keptAside(_ bench: Bench) -> [String] {
        files(bench.folder).filter { $0.hasPrefix("Parts-damaged-") }.flatMap { files(bench.folder.appendingPathComponent($0)) }
    }

    @Test func unfinishedDataOfADamagedFileIsKept() async throws {
        let bench = Bench()
        let id = bench.add("a.zip")[0]
        await bench.receive("a.zip", 400)
        await bench.manager.shutdown()
        try Data("{ not json".utf8).write(to: stateFile(bench))
        await bench.relaunch()
        #expect(bench.manager.items.isEmpty)
        #expect(keptAside(bench) == ["\(id).part"])
        await bench.relaunch()
        #expect(keptAside(bench) == ["\(id).part"], "the next launch leaves it alone too")
    }

    @Test func oneDamagedEntryDoesNotDropTheOthers() async throws {
        let bench = Bench()
        let night = bench.manager.addQueue(named: "Night queue")
        let ids = bench.add("a.zip", "b.zip") + bench.add("n.zip", to: night)
        await bench.receive("a.zip", 300)
        await bench.receive("b.zip", 400)
        await bench.manager.shutdown()
        var state = try JSONSerialization.jsonObject(with: Data(contentsOf: stateFile(bench))) as! [String: Any]
        var items = state["items"] as! [[String: Any]], queues = state["queues"] as! [[String: Any]]
        items[0]["fileName"] = nil
        queues[1]["name"] = nil
        (state["items"], state["queues"]) = (items, queues)
        try JSONSerialization.data(withJSONObject: state).write(to: stateFile(bench))
        await bench.relaunch()
        #expect(bench.manager.items.map(\.id) == Array(ids[1...]))
        #expect(bench.manager.item(ids[2])?.queueID == nil, "its queue is gone")
        #expect(bench.manager.queues.map(\.id) == [DownloadQueue.mainID])
        #expect(files(bench.folder).contains { $0.hasPrefix("state-damaged-") })
        #expect(keptAside(bench) == ["\(ids[0]).part"])
        await bench.untilRunning("b.zip")
        #expect(bench.transfer.runs.last?.checkpoint?.receivedBytes == 400)
    }

    @Test func whatABrowserHandedOverSurvivesQuitting() async {
        let bench = Bench(asks: true)
        let download = CapturedDownload(url: bench.url("a.zip"), fileName: "a.zip", askedByUser: true)
        #expect(await bench.manager.offer(download, browser: "Chrome") == nil)
        await bench.receive("a.zip", 300)
        await bench.manager.propose(bench.url("typed.zip"))
        await bench.untilRunning("typed.zip")
        await bench.relaunch()
        #expect(bench.manager.items.map(\.fileName) == ["a.zip"])
        #expect(bench.manager.items.first?.state == .paused)
        #expect(bench.manager.items.first?.receivedBytes == 300)
        #expect(bench.transfer.runs.count == 2, "nobody asked for it to start")
    }

    @Test func quittingNeverReplacesAnUnfinishedDownload() async {
        let bench = Bench()
        let old = bench.add("a.zip")[0]
        await bench.receive("a.zip", 300)
        bench.manager.pause([old])
        bench.manager.settings.showsFileInfo = true
        let download = CapturedDownload(url: bench.url("a.zip"), fileName: "a.zip", askedByUser: true)
        bench.clock.now += 60
        #expect(await bench.manager.offer(download, browser: "Chrome") == nil)
        _ = bench.manager.resolveDuplicate(bench.manager.pending[0].id, choice: .replace, always: false)
        await bench.relaunch()
        #expect(bench.manager.items.count == 2)
        #expect(bench.manager.item(old)?.receivedBytes == 300)
    }

    /// The window of the question closes while the app quits, and a closed window means "cancel".
    @Test(arguments: [true, false]) func aWindowThatClosesWhileQuittingDeletesNothing(stopsSlowly: Bool) async {
        let bench = Bench(asks: true)
        bench.transfer.stopsSlowly = stopsSlowly
        let clicked = CapturedDownload(url: bench.url("a.zip"), fileName: "a.zip", askedByUser: true)
        #expect(await bench.manager.offer(clicked, browser: "Chrome") == nil)
        await bench.receive("a.zip", 400)
        let id = bench.manager.pending[0].id
        let quit = Task { await bench.manager.shutdown() }
        await bench.until("in the list", { bench.manager.pending.isEmpty })
        bench.manager.discard(id)
        await quit.value
        #expect(bench.partExists(id))
        await bench.relaunch()
        bench.manager.resume([id])
        await bench.untilRunning("a.zip")
        #expect(bench.transfer.runs.last?.checkpoint?.receivedBytes == 400)
    }
}
