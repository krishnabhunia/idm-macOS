import Foundation
import Testing
@testable import DownloadCore

@MainActor
@Suite struct ActionTests {
    @Test func pauseAndResumeGoOnFromTheSamePlace() async {
        let bench = Bench()
        let id = bench.add("a.zip")[0]
        await bench.receive("a.zip", 400)
        bench.manager.pause([id])
        #expect(bench.state(id) == .paused)
        #expect(bench.manager.progress[id] == nil)
        await bench.until("stopped", { bench.manager.runs.isEmpty })
        bench.manager.resume([id])
        await bench.untilRunning("a.zip")
        #expect(bench.transfer.runs[1].checkpoint?.receivedBytes == 400)
    }

    @Test func aTransferThatStopsLateCannotDisturbTheNextOne() async {
        let bench = Bench()
        bench.transfer.stopsSlowly = true
        let id = bench.add("a.zip")[0]
        await bench.receive("a.zip", 400)
        bench.manager.pause([id])
        bench.manager.resume([id])
        #expect(bench.state(id) == .waiting, "two transfers never write to the same file")
        #expect(bench.transfer.runs.count == 1)
        await bench.until("runs again", { bench.transfer.runs.count == 2 && bench.state(id) == .downloading })
        #expect(bench.manager.item(id)?.receivedBytes == 400, "late progress is ignored")
        #expect(bench.transfer.runs[1].checkpoint?.receivedBytes == 400)
    }

    @Test func pausingWhatCannotBeResumedStartsFromZero() async {
        let bench = Bench()
        bench.transfer.answer(bench.address("a.zip"), .success(FakeTransfer.file(bench.address("a.zip"), resumes: false)))
        let ids = bench.add("a.zip", "b.zip")
        await bench.receive("a.zip", 400)
        await bench.receive("b.zip", 100)
        #expect(bench.manager.bytesLostByPausing(Set(ids)) == 400)
        bench.manager.pauseAll()
        #expect(bench.manager.item(ids[0])?.receivedBytes == 0)
        #expect(bench.manager.item(ids[1])?.receivedBytes == 100)
        await bench.until("stopped", { bench.manager.runs.isEmpty })
        #expect(!bench.partExists(ids[0]) && bench.partExists(ids[1]))
        #expect(bench.manager.bytesLostByPausing(Set(ids)) == 0)
        bench.manager.resume([ids[0]])
        await bench.untilRunning("a.zip")
        #expect(bench.transfer.runs.last?.checkpoint == nil)
    }

    @Test func pausingTheLastDownloadStopsWaitingOnesToo() {
        let bench = Bench()
        bench.manager.settings.simultaneousOutsideQueues = 1
        let ids = bench.add("a.zip", "b.zip")
        bench.manager.pauseAll()
        #expect(ids.allSatisfy { bench.state($0) == .paused })
        bench.pass(60)
        #expect(ids.allSatisfy { bench.state($0) == .paused })
    }

    @Test func aLimitForOneRunIsDroppedOnPause() async {
        let bench = Bench()
        let ids = bench.add("a.zip", "b.zip")
        bench.manager.setSpeedLimit(50, keepsAfterPause: false, for: ids[0])
        bench.manager.setSpeedLimit(60, keepsAfterPause: true, for: ids[1])
        bench.manager.pause(Set(ids))
        #expect(ids.map { bench.manager.item($0)?.speedLimit } == [nil, 60])
    }

    @Test func restartDeletesAndBeginsAgain() async {
        let bench = Bench()
        let id = bench.add("a.zip")[0]
        await bench.receive("a.zip", 400)
        bench.manager.restart(id, with: bench.url("b.zip"))
        #expect(bench.manager.item(id)?.receivedBytes == 0)
        await bench.untilRunning("b.zip")
        #expect(bench.transfer.runs[1].checkpoint == nil)
        await bench.finish("b.zip")
        #expect(bench.state(id) == .finished)
    }

    @Test func removingAnUnfinishedDownloadDeletesItsData() async {
        let bench = Bench()
        let ids = bench.add("a.zip", "b.zip")
        await bench.receive("a.zip", 400)
        await bench.receive("b.zip", 400)
        bench.manager.pause([ids[1]])
        await bench.until("paused", { bench.manager.runs.count == 1 })
        bench.manager.remove(Set(ids), movesFilesToTrash: false)
        #expect(bench.manager.items.isEmpty)
        await bench.until("deleted", { !bench.partExists(ids[0]) && !bench.partExists(ids[1]) })
        #expect(bench.system.trashed.isEmpty)
    }

    @Test func aFinishedFileGoesToTheTrashOnlyWhenAsked() async {
        let bench = Bench()
        let ids = bench.add("a.zip", "b.zip", "c.zip")
        await bench.finish("a.zip")
        await bench.finish("b.zip")
        bench.manager.remove([ids[0]], movesFilesToTrash: true)
        #expect(bench.system.trashed == ["a.zip"])
        bench.manager.clearFinished()
        #expect(bench.manager.items.map(\.id) == [ids[2]])
        #expect(bench.fileExists("Compressed/b.zip"))
    }

    @Test func theTrashNeverGetsTheFileOfAnotherEntry() async throws {
        let bench = Bench()
        let old = bench.add("a.zip")[0]
        await bench.finish("a.zip")
        try FileManager.default.removeItem(at: bench.manager.items[0].fileURL)
        let new = bench.manager.addBatch([bench.manager.batchEntry(for: bench.url("b.zip"))], folder: nil, categoryID: nil, start: .now)[0]
        bench.manager.change(new) { $0.fileName = "a.zip" }
        await bench.finish("b.zip")
        #expect(bench.manager.item(new)?.fileURL == bench.manager.item(old)?.fileURL)
        bench.manager.remove([old], movesFilesToTrash: true)
        #expect(bench.system.trashed.isEmpty)
        #expect(bench.fileExists("Compressed/a.zip"))
        bench.manager.remove([new], movesFilesToTrash: true)
        #expect(bench.system.trashed == ["a.zip"])
    }

    // MARK: A new URL

    private func expired(_ bench: Bench) async -> UUID {
        let id = bench.add("a.zip")[0]
        await bench.receive("a.zip", 470)
        await bench.fail("a.zip", .forbidden)
        return id
    }

    @Test func theSameFileGoesOnFromTheNewURL() async {
        let bench = Bench()
        let id = await expired(bench)
        let outcome = await bench.manager.refreshURL(id, with: bench.url("new.zip"), context: .init(cookies: "fresh=1"))
        #expect(outcome == .continued)
        await bench.untilRunning("new.zip")
        let run = bench.transfer.runs[1]
        #expect(run.checkpoint?.receivedBytes == 470)
        #expect(run.checkpoint?.finalURL == bench.url("new.zip"))
        #expect(run.context.cookies == "fresh=1")
        #expect(bench.manager.item(id)?.url == bench.url("new.zip"))
    }

    @Test func aFileOfAnotherSizeIsRefused() async {
        let bench = Bench()
        let id = await expired(bench)
        bench.transfer.answer(bench.address("new.zip"), .success(FakeTransfer.file(bench.address("new.zip"), size: 1200)))
        #expect(await bench.manager.refreshURL(id, with: bench.url("new.zip")) == .differentFile(newSize: 1200))
        #expect(bench.state(id) == .urlExpired)
        #expect(bench.manager.item(id)?.url == bench.url("a.zip"))
        #expect(bench.partExists(id))
    }

    @Test func theSameServerWithAnotherETagHasAnotherFile() async {
        let bench = Bench()
        let id = await expired(bench)
        bench.transfer.answer(bench.address("new.zip"), .success(FakeTransfer.file(bench.address("new.zip"), etag: "\"2\"")))
        #expect(await bench.manager.refreshURL(id, with: bench.url("new.zip")) == .differentFile(newSize: 1000))
        let mirror = "https://mirror.example.net/a.zip"
        bench.transfer.answer(mirror, .success(FakeTransfer.file(mirror, etag: "\"2\"")))
        #expect(await bench.manager.refreshURL(id, with: URL(string: mirror)!) == .continued)
    }

    @Test func anotherWeakETagIsAnotherFileToo() async {
        let bench = Bench()
        bench.transfer.answer(bench.address("a.zip"), .success(FakeTransfer.file(bench.address("a.zip"), etag: "W/\"1\"")))
        let id = await expired(bench)
        bench.transfer.answer(bench.address("new.zip"), .success(FakeTransfer.file(bench.address("new.zip"), etag: "W/\"2\"")))
        #expect(await bench.manager.refreshURL(id, with: bench.url("new.zip")) == .differentFile(newSize: 1000))
        bench.transfer.answer(bench.address("new.zip"), .success(FakeTransfer.file(bench.address("new.zip"), etag: "\"1\"")))
        #expect(await bench.manager.refreshURL(id, with: bench.url("new.zip")) == .continued)
    }

    @Test func aFailedCheckChangesNothing() async {
        let bench = Bench()
        let id = await expired(bench)
        bench.transfer.answer(bench.address("new.zip"), .failure(.notFound))
        #expect(await bench.manager.refreshURL(id, with: bench.url("new.zip")) == .failed(.notFound))
        bench.transfer.answer(bench.address("new.zip"), .success(FakeTransfer.file(bench.address("new.zip"), resumes: false)))
        #expect(await bench.manager.refreshURL(id, with: bench.url("new.zip")) == .failed(.unexpectedReply("this server can't resume the file")))
        #expect(bench.state(id) == .urlExpired)
    }

    @Test func aTypedLoginNeverGoesToAnotherServer() async {
        let bench = Bench()
        let id = bench.add("a.zip")[0]
        await bench.fail("a.zip", .loginRefused(realm: nil))
        bench.manager.provideLogin(Credential(userName: "reader", password: "pw"), for: id, saves: false)
        await bench.untilRunning("a.zip")
        _ = await bench.manager.refreshURL(id, with: URL(string: "https://elsewhere.example/a.zip")!)
        #expect(bench.transfer.probes.last?.credential == nil)
    }

    @Test func cookiesNeverGoToAnotherServer() async {
        let bench = Bench()
        let context = RequestContext(cookies: "session=1")
        let entry = bench.manager.batchEntry(for: bench.url("a.zip"))
        let id = bench.manager.addBatch([entry], folder: nil, categoryID: nil, start: .now, context: context)[0]
        await bench.fail("a.zip", .notFound)
        _ = await bench.manager.refreshURL(id, with: URL(string: "https://elsewhere.example/a.zip")!)
        #expect(bench.transfer.probes.last?.context.cookies == nil)
        bench.manager.edit(id, url: URL(string: "https://elsewhere.example/b.zip")!, note: "")
        #expect(bench.manager.item(id)?.context.cookies == nil)
    }

    @Test(arguments: [("https://example.org/b.zip", true), ("https://EXAMPLE.org:443/b.zip", true), ("http://example.org/b.zip", false),
                      ("https://example.org:8443/b.zip", false), ("https://www.example.org/b.zip", false)])
    func cookiesStayWithTheirSite(_ url: String, _ keeps: Bool) {
        let context = RequestContext(referrer: "r", cookies: "session=1")
        let moved = context.moved(from: URL(string: "https://example.org/a.zip")!, to: URL(string: url)!)
        #expect(moved.cookies == (keeps ? "session=1" : nil))
        #expect(moved.referrer == "r")
    }

    // MARK: Get Info, categories, logins

    @Test func editChangesTheURLOnlyWhenNotRunning() async {
        let bench = Bench()
        let id = bench.add("a.zip")[0]
        await bench.receive("a.zip", 100)
        bench.manager.edit(id, url: bench.url("b.zip"), note: "hello")
        #expect(bench.manager.item(id)?.note == "hello")
        #expect(bench.manager.item(id)?.url == bench.url("a.zip"))
        bench.manager.pause([id])
        await bench.until("stopped", { bench.manager.runs.isEmpty })
        bench.manager.edit(id, url: bench.url("b.zip"), note: "")
        #expect(bench.manager.item(id)?.url == bench.url("b.zip"))
        #expect(bench.manager.item(id)?.checkpoint?.finalURL == bench.url("b.zip"))
    }

    @Test func categoriesAreTidiedAndCanBeDeleted() {
        let bench = Bench()
        bench.manager.save(DownloadCategory(name: "Images", fileTypes: [".PNG", " jpg", ""], folder: bench.downloads))
        #expect(bench.manager.categories.last?.fileTypes == ["png", "jpg"])
        let id = bench.add("a.png")[0]
        let category = bench.manager.categories.last!.id
        #expect(bench.manager.item(id)?.categoryID == category)
        bench.manager.deleteCategory(category)
        #expect(bench.manager.item(id)?.categoryID == nil)
        #expect(bench.manager.categories.count == 5)
    }

    @Test func aLoginCanBeChangedWithoutItsPassword() throws {
        let bench = Bench()
        var login = SiteLogin(pattern: "example.org", userName: "a")
        try bench.manager.save(login, password: "pw")
        login.userName = "b"
        try bench.manager.save(login, password: nil)
        #expect(bench.manager.logins == [login])
        #expect(try bench.credentials.password(for: login.id) == "pw")
        try bench.manager.deleteLogin(login.id)
        #expect(bench.manager.logins.isEmpty)
        #expect(try bench.credentials.password(for: login.id) == nil)
    }
}
