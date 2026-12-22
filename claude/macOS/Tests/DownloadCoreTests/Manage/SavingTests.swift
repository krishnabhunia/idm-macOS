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
}
