import Foundation
import Testing
@testable import DownloadCore

@MainActor
@Suite struct AddingTests {
    @Test func asksBeforeTheServerHasAnswered() async {
        let bench = Bench(asks: true)
        bench.transfer.delay(bench.address("a.zip"), milliseconds: 60)
        let proposal = Task { await bench.manager.propose(bench.url("a.zip")) }
        await bench.until("asked", { !bench.asked.isEmpty })
        #expect(bench.asked[0].isChecking)
        #expect(bench.asked[0].fileName == "a.zip")
        let pending = await proposal.value
        #expect(!pending.isChecking)
        #expect(pending.totalBytes == 1000)
        #expect(pending.canResume == true)
        #expect(bench.asked.count == 1)
    }

    @Test func theServerKnowsTheNameBetter() async {
        let bench = Bench(asks: true)
        bench.transfer.answer(bench.address("get"), .success(FakeTransfer.file(bench.address("get"), name: "report.pdf")))
        let pending = await bench.manager.propose(bench.url("get"))
        #expect(pending.fileName == "report.pdf")
        #expect(bench.manager.category(pending.categoryID)?.name == "Documents")
        #expect(pending.folder == bench.downloads.appendingPathComponent("Documents", isDirectory: true))
    }

    @Test func aSuggestedNameIsKept() async {
        let bench = Bench(asks: true)
        bench.transfer.answer(bench.address("get"), .success(FakeTransfer.file(bench.address("get"), name: "report.pdf")))
        #expect(await bench.manager.propose(bench.url("get"), suggestedName: "mine.zip").fileName == "mine.zip")
    }

    @Test func otherTypesGoToTheDownloadsFolder() async {
        let bench = Bench(asks: true)
        let pending = await bench.manager.propose(bench.url("a.xyz"))
        #expect(pending.categoryID == nil)
        #expect(pending.folder == bench.downloads)
    }

    @Test func showsWhyTheServerCouldNotBeAsked() async {
        let bench = Bench(asks: true)
        bench.transfer.answer(bench.address("a.zip"), .failure(.loginRefused(realm: "Staff")))
        let pending = await bench.manager.propose(bench.url("a.zip"))
        #expect(pending.problem == .loginRefused(realm: "Staff"))
        #expect(!pending.isChecking)
        #expect(bench.transfer.runs.isEmpty)
        #expect(await bench.manager.propose(URL(string: "ftp://example.org/a.zip")!).problem != nil)
        #expect(bench.transfer.probes.count == 1)
    }

    @Test func fetchesWhileTheUserDecidesAndGoesOnFromThere() async throws {
        let bench = Bench(asks: true)
        let pending = await bench.manager.propose(bench.url("a.zip"))
        await bench.receive("a.zip", 300)
        let id = try #require(await bench.manager.confirm(pending, start: .now))
        #expect(bench.manager.pending.isEmpty)
        #expect(bench.state(id) == .downloading)
        #expect(bench.manager.item(id)?.receivedBytes == 300)
        #expect(bench.transfer.runs.count == 1, "the same transfer goes on")
        #expect(bench.events(of: id) == ["started"])
        await bench.finish("a.zip")
        #expect(bench.state(id) == .finished)
        #expect(bench.fileExists("Compressed/a.zip"))
    }

    @Test func downloadLaterKeepsWhatWasFetched() async throws {
        let bench = Bench(asks: true)
        let pending = await bench.manager.propose(bench.url("a.zip"))
        await bench.receive("a.zip", 300)
        let id = try #require(await bench.manager.confirm(pending, start: .later(queue: nil)))
        #expect(bench.state(id) == .paused)
        await bench.until("the last checkpoint is kept", { bench.manager.item(id)?.checkpoint?.receivedBytes == 300 })
        #expect(bench.partExists(id))
        #expect(bench.manager.settings.queueForLater == nil)
        bench.manager.resume([id])
        await bench.until("runs again", { bench.transfer.runs.count == 2 })
        #expect(bench.transfer.runs[1].checkpoint?.receivedBytes == 300)
    }

    @Test func downloadLaterThrowsAwayWhatCannotBeResumed() async throws {
        let bench = Bench(asks: true)
        bench.transfer.answer(bench.address("a.zip"), .success(FakeTransfer.file(bench.address("a.zip"), resumes: false)))
        let pending = await bench.manager.propose(bench.url("a.zip"))
        await bench.receive("a.zip", 300)
        let id = try #require(await bench.manager.confirm(pending, start: .later(queue: nil)))
        #expect(bench.state(id) == .notStarted)
        #expect(bench.manager.item(id)?.receivedBytes == 0)
        await bench.until("deleted", { !bench.partExists(id) })
    }

    @Test func downloadLaterInARunningQueueTakesItsTurn() async throws {
        let bench = Bench(asks: true)
        bench.manager.settings.fetchesWhileFileInfoIsOpen = false
        let pending = await bench.manager.propose(bench.url("a.zip"))
        #expect(bench.transfer.runs.isEmpty)
        let id = try #require(await bench.manager.confirm(pending, start: .later(queue: DownloadQueue.mainID)))
        #expect(bench.manager.item(id)?.queueID == DownloadQueue.mainID)
        #expect(bench.state(id)?.isActive == true)
    }

    @Test func aFileFetchedCompletelyWhileAskingNeedsNoSecondTransfer() async throws {
        let bench = Bench(asks: true)
        let pending = await bench.manager.propose(bench.url("a.zip"))
        await bench.untilRunning("a.zip")
        bench.transfer.finish(bench.address("a.zip"))
        await bench.until("fetched", { bench.manager.runs.isEmpty })
        #expect(!bench.fileExists("Compressed/a.zip"))
        let id = try #require(await bench.manager.confirm(pending, start: .now))
        await bench.until("finished", { bench.state(id) == .finished })
        #expect(bench.transfer.runs.count == 1)
    }

    @Test func confirmUsesWhatTheUserChanged() async throws {
        let bench = Bench(asks: true)
        var pending = await bench.manager.propose(bench.url("a.zip"))
        pending.fileName = "mine.zip"
        pending.note = "for Friday"
        pending.folder = bench.folder.appendingPathComponent("Elsewhere", isDirectory: true)
        let id = try #require(await bench.manager.confirm(pending, start: .now, remembersFolder: true))
        let item = try #require(bench.manager.item(id))
        #expect(item.fileName == "mine.zip")
        #expect(item.note == "for Friday")
        #expect(item.folder == pending.folder)
        #expect(bench.manager.category(item.categoryID)?.folder == pending.folder)
        #expect(await bench.manager.confirm(pending, start: .now) == nil, "only once")
    }

    @Test func confirmWithAnotherURLStartsFromNothing() async throws {
        let bench = Bench(asks: true)
        var pending = await bench.manager.propose(bench.url("a.zip"))
        await bench.receive("a.zip", 300)
        pending.url = bench.url("b.zip")
        let id = try #require(await bench.manager.confirm(pending, start: .now))
        await bench.untilRunning("b.zip")
        #expect(bench.transfer.runs.last?.checkpoint == nil)
        #expect(bench.manager.item(id)?.receivedBytes == 0)
    }

    @Test func aNameFoundAfterConfirmingStillCounts() async throws {
        let bench = Bench(asks: true)
        let address = bench.address("get")
        bench.transfer.answer(address, .success(FakeTransfer.file(address, name: "report.pdf")))
        bench.transfer.delay(address, milliseconds: 40)
        let proposal = Task { await bench.manager.propose(bench.url("get")) }
        await bench.until("asked", { !bench.asked.isEmpty })
        let id = try #require(await bench.manager.confirm(bench.asked[0], start: .now))
        await bench.untilRunning("get")
        #expect(bench.manager.item(id)?.fileName == "report.pdf")
        #expect(bench.manager.item(id)?.folder.lastPathComponent == "Documents")
        _ = await proposal.value
        #expect(bench.manager.pending.isEmpty)
        #expect(bench.manager.items.count == 1)
    }

    @Test func discardDeletesWhatWasFetched() async {
        let bench = Bench(asks: true)
        let pending = await bench.manager.propose(bench.url("a.zip"))
        await bench.receive("a.zip", 300)
        bench.manager.discard(pending.id)
        await bench.until("deleted", { !bench.partExists(pending.id) && bench.manager.runs.isEmpty })
        #expect(bench.manager.pending.isEmpty)
        #expect(bench.manager.items.isEmpty)
    }

    @Test func withoutAskingItStartsStraightAway() async {
        let bench = Bench()
        let pending = await bench.manager.propose(bench.url("a.zip"))
        #expect(bench.asked.isEmpty)
        #expect(bench.state(pending.id)?.isActive == true)
        #expect(bench.events(of: pending.id) == ["started"])
        #expect(bench.transfer.probes.isEmpty)
    }

    @Test func theSameURLTwiceBringsBackTheOpenQuestion() async {
        let bench = Bench(asks: true)
        let first = await bench.manager.propose(bench.url("a.zip"))
        let second = await bench.manager.propose(bench.url("a.zip"), origin: .clipboard)
        #expect(first.id == second.id)
        #expect(bench.manager.pending.count == 1)
        #expect(bench.asked.map(\.id) == [first.id, first.id])
    }

    @Test func downloadLaterDoesNotStartOnAFreshInstall() async throws {
        let bench = Bench(asks: true)
        let pending = await bench.manager.propose(bench.url("a.zip"))
        let id = try #require(await bench.manager.confirm(pending, start: .later(queue: bench.manager.settings.queueForLater)))
        #expect(bench.state(id)?.isActive == false)
        #expect(bench.manager.item(id)?.queueID == nil)
        #expect(bench.events(of: id).isEmpty)
    }

    // MARK: Already in the list

    private func benchWithDuplicate(asks: Bool = true) async -> (Bench, old: UUID, pending: PendingDownload) {
        let bench = Bench()
        let old = bench.add("a.pdf")[0]
        await bench.finish("a.pdf")
        bench.manager.settings.showsFileInfo = asks
        return (bench, old, await bench.manager.propose(bench.url("a.pdf")))
    }

    @Test func asksAboutADuplicateEvenWithoutFileInfo() async {
        let (bench, old, pending) = await benchWithDuplicate(asks: false)
        #expect(pending.duplicateOf == old)
        #expect(bench.asked.first?.duplicateOf == old)
        #expect(bench.manager.items.count == 1)
        #expect(bench.transfer.runs.count == 1, "nothing is fetched before the answer")
        #expect(bench.manager.resolveDuplicate(pending.id, choice: .keepBoth, always: false) == nil)
        #expect(bench.state(pending.id)?.isActive == true)
    }

    @Test func keepBothTakesTheNextFreeName() async {
        let (bench, _, pending) = await benchWithDuplicate()
        let resolved = bench.manager.resolveDuplicate(pending.id, choice: .keepBoth, always: true)
        #expect(resolved?.fileName == "a (2).pdf")
        #expect(resolved?.duplicateOf == nil)
        #expect(bench.manager.settings.duplicateChoice == .keepBoth)
        await bench.until("fetches now", { bench.transfer.runs.count == 2 })
    }

    @Test func replaceKeepsTheOldFileUntilTheNewOneIsComplete() async throws {
        let (bench, old, pending) = await benchWithDuplicate()
        let resolved = try #require(bench.manager.resolveDuplicate(pending.id, choice: .replace, always: false))
        #expect(resolved.fileName == "a.pdf")
        let id = try #require(await bench.manager.confirm(resolved, start: .now))
        #expect(bench.state(old) == .finished)
        #expect(bench.fileExists("Documents/a.pdf"))
        await bench.until("runs", { bench.manager.item(id)?.state == .downloading && bench.transfer.isRunning(bench.address("a.pdf")) })
        bench.transfer.finish(bench.address("a.pdf"))
        await bench.until("finished", { bench.state(id) == .finished })
        #expect(bench.system.trashed == ["a.pdf"])
        #expect(bench.manager.items.map(\.id) == [id])
        #expect(bench.manager.item(id)?.fileName == "a.pdf")
    }

    @Test func replacingAnUnfinishedDownloadRemovesItAtOnce() async throws {
        let bench = Bench()
        let old = bench.add("a.zip")[0]
        await bench.receive("a.zip", 100)
        bench.manager.settings.showsFileInfo = true
        let pending = await bench.manager.propose(bench.url("a.zip"))
        let resolved = try #require(bench.manager.resolveDuplicate(pending.id, choice: .replace, always: false))
        let id = try #require(await bench.manager.confirm(resolved, start: .now))
        #expect(bench.manager.items.map(\.id) == [id])
        await bench.until("old data deleted", { !bench.partExists(old) })
        #expect(bench.system.trashed.isEmpty)
    }

    @Test func openingTheExistingFileNeedsNothingMore() async {
        let (bench, _, pending) = await benchWithDuplicate()
        #expect(bench.manager.resolveDuplicate(pending.id, choice: .openExisting, always: false) == nil)
        #expect(bench.system.opened == ["a.pdf"])
        #expect(bench.manager.pending.isEmpty)
    }

    @Test func aRememberedChoiceIsNotAskedAgain() async {
        let bench = Bench()
        bench.add("a.pdf")
        await bench.finish("a.pdf")
        bench.manager.settings.duplicateChoice = .openExisting
        await bench.manager.propose(bench.url("a.pdf"))
        #expect(bench.asked.isEmpty)
        #expect(bench.system.opened == ["a.pdf"])
        bench.manager.settings.duplicateChoice = .keepBoth
        let second = await bench.manager.propose(bench.url("a.pdf"))
        #expect(bench.asked.isEmpty)
        #expect(bench.manager.item(second.id)?.fileName == "a (2).pdf")
    }

    @Test func aMissingFileIsNotOpened() async throws {
        let bench = Bench()
        bench.add("a.pdf")
        await bench.finish("a.pdf")
        bench.manager.settings.duplicateChoice = .openExisting
        try FileManager.default.removeItem(at: bench.manager.items[0].fileURL)
        await bench.manager.propose(bench.url("a.pdf"))
        #expect(bench.asked.first?.duplicateOf == bench.manager.items[0].id)
        #expect(bench.system.opened.isEmpty)
    }

    @Test func anUnfinishedDownloadIsNotOpenedEither() async {
        let bench = Bench()
        let old = bench.add("a.pdf")[0]
        bench.manager.pause([old])
        bench.manager.settings.duplicateChoice = .openExisting
        await bench.manager.propose(bench.url("a.pdf"))
        #expect(bench.asked.first?.duplicateOf == old)
    }

    // MARK: Logins

    @Test func aSavedLoginIsUsedByItself() async throws {
        let bench = Bench(asks: true)
        try bench.manager.save(SiteLogin(pattern: "*.org", userName: "wide"), password: "w")
        try bench.manager.save(SiteLogin(pattern: "example.org", userName: "reader"), password: "secret")
        let pending = await bench.manager.propose(bench.url("a.zip"))
        #expect(bench.transfer.probes[0].credential == Credential(userName: "reader", password: "secret"))
        let id = try #require(await bench.manager.confirm(pending, start: .later(queue: nil)))
        bench.manager.resume([id])
        await bench.untilRunning("a.zip")
        #expect(bench.manager.item(id)?.loginID == bench.manager.logins[1].id)
        await bench.manager.propose(URL(string: "https://elsewhere.example/a.zip")!)
        #expect(bench.transfer.probes.last?.credential == nil)
    }

    @Test func aTypedLoginIsSavedOnlyWhenTheServerAcceptsIt() async throws {
        let bench = Bench(asks: true)
        bench.transfer.answer(bench.address("a.zip"), .failure(.loginRefused(realm: nil)))
        let wrong = Credential(userName: "reader", password: "wrong"), right = Credential(userName: "reader", password: "right")
        let pending = await bench.manager.propose(bench.url("a.zip"), login: wrong, savesLogin: true)
        #expect(bench.transfer.probes[0].credential == wrong)
        #expect(bench.manager.logins.isEmpty)
        bench.transfer.answer(bench.address("a.zip"), .success(FakeTransfer.file(bench.address("a.zip"))))
        await bench.manager.retryCheck(pending.id, login: right, savesLogin: true)
        #expect(bench.manager.pending[0].problem == nil)
        #expect(bench.manager.logins.map(\.pattern) == ["example.org"])
        #expect(try bench.credentials.password(for: bench.manager.logins[0].id) == "right")
    }

    @Test func aTypedLoginThatIsNotSavedStaysWithItsDownload() async {
        let bench = Bench(asks: true)
        await bench.manager.propose(bench.url("a.zip"), login: Credential(userName: "a", password: "b"))
        #expect(bench.manager.logins.isEmpty)
        await bench.until("fetches", { bench.transfer.runs.count == 1 })
        #expect(bench.transfer.runs[0].credential?.password == "b")
    }

    @Test func aLoginInsideTheURLIsTakenOut() async {
        let bench = Bench()
        await bench.manager.propose(URL(string: "https://me:secret@example.org/a.zip")!)
        await bench.untilRunning("a.zip")
        #expect(bench.manager.items[0].url == bench.url("a.zip"))
        #expect(bench.transfer.runs[0].credential == Credential(userName: "me", password: "secret"))
    }

    @Test func aSavedLoginIsNotSentWithoutEncryption() async throws {
        let bench = Bench(asks: true)
        try bench.manager.save(SiteLogin(pattern: "example.org", userName: "reader"), password: "secret")
        await bench.manager.propose(URL(string: "http://example.org/a.zip")!)
        await bench.manager.propose(URL(string: "https://example.org:8443/a.zip")!)
        #expect(bench.transfer.probes.map(\.credential) == [nil, nil])
    }

    @Test(arguments: [("http://example.org/a.zip", "http://example.org"), ("https://example.org:8443/a.zip", "example.org:8443")])
    func aLoginIsSavedForTheAddressItWasTypedFor(_ url: String, _ pattern: String) async {
        let bench = Bench(asks: true)
        let login = Credential(userName: "reader", password: "right")
        await bench.manager.propose(URL(string: url)!, login: login, savesLogin: true)
        #expect(bench.manager.logins.map(\.pattern) == [pattern])
        await bench.manager.propose(URL(string: url)!.deletingLastPathComponent().appendingPathComponent("b.zip"))
        #expect(bench.transfer.probes.last?.credential == login)
        await bench.manager.propose(URL(string: "https://example.org:9000/c.zip")!)
        #expect(bench.transfer.probes.last?.credential == nil)
    }

    @Test func aTypedLoginStaysWithItsProtocolAndPort() async throws {
        let bench = Bench()
        let id = bench.add("a.zip")[0]
        await bench.fail("a.zip", .loginRefused(realm: nil))
        bench.manager.provideLogin(Credential(userName: "reader", password: "pw"), for: id, saves: false)
        await bench.untilRunning("a.zip")
        for url in ["http://example.org/a.zip", "https://example.org:8443/a.zip"] {
            _ = await bench.manager.refreshURL(id, with: URL(string: url)!)
            #expect(bench.transfer.probes.last?.credential == nil)
            bench.manager.edit(id, url: bench.url("a.zip"), note: "")
        }
    }

    // MARK: Batch

    @Test func batchEntriesKnowTheirNameAndCategory() {
        let bench = Bench()
        let entry = bench.manager.batchEntry(for: bench.url("survey%20part-1.ZIP"), isSelected: false)
        #expect(entry.fileName == "survey part-1.ZIP")
        #expect(bench.manager.category(entry.categoryID)?.name == "Compressed")
        #expect(!entry.isSelected)
    }

    @Test func addsOnlyTheSelectedEntriesToAQueue() {
        let bench = Bench()
        let queue = bench.manager.addQueue(named: "Night queue")
        let entries = [bench.manager.batchEntry(for: bench.url("a.zip")), bench.manager.batchEntry(for: bench.url("b.zip"), isSelected: false),
                       bench.manager.batchEntry(for: bench.url("c.pdf"))]
        let ids = bench.manager.addBatch(entries, folder: nil, categoryID: nil, start: .queue(queue))
        let items = bench.manager.items(inQueue: queue)
        #expect(items.map(\.id) == ids)
        #expect(items.map(\.fileName) == ["a.zip", "c.pdf"])
        #expect(items.map(\.folder.lastPathComponent) == ["Compressed", "Documents"])
        #expect(items.allSatisfy { $0.state == .notStarted })
        #expect(bench.manager.waitingCount == 2)
    }

    @Test func aBatchCanGoToOneFolder() {
        let bench = Bench()
        let folder = bench.folder.appendingPathComponent("One", isDirectory: true)
        let music = bench.manager.categories[2].id
        bench.manager.addBatch([bench.manager.batchEntry(for: bench.url("a.zip"))], folder: folder, categoryID: music, start: .now)
        #expect(bench.manager.items[0].folder == folder)
        #expect(bench.manager.items[0].categoryID == music)
    }

    @Test func sizesAreCheckedSixAtATime() async {
        let bench = Bench()
        let entries = (0..<20).map { bench.manager.batchEntry(for: bench.url("\($0).zip")) }
        for entry in entries { bench.transfer.delay(entry.url.absoluteString, milliseconds: 5) }
        bench.transfer.answer(bench.address("3.zip"), .failure(.notFound))
        bench.transfer.answer(bench.address("4.zip"), .success(FakeTransfer.file(bench.address("4.zip"), size: nil)))
        let sizes = await bench.manager.sizes(for: entries, context: .init(cookies: "a=b"))
        #expect(sizes.count == 18)
        #expect(sizes[entries[0].id] == 1000)
        #expect(sizes[entries[3].id] == nil && sizes[entries[4].id] == nil)
        #expect(bench.transfer.mostProbesAtOnce <= 6)
        #expect(bench.transfer.probes.allSatisfy { $0.context.cookies == "a=b" })
    }

    @Test func cookiesOfAListGoOnlyToTheSiteOfItsPage() async {
        let bench = Bench()
        let entries = ["https://example.org/a.zip", "http://example.org/b.zip", "https://example.org:8443/c.zip"]
            .map { bench.manager.batchEntry(for: URL(string: $0)!) }
        let context = RequestContext(sourcePage: bench.url("page"), cookies: "session=1")
        _ = await bench.manager.sizes(for: entries, context: context)
        #expect(Set(bench.transfer.probes.filter { $0.context.cookies != nil }.map(\.url)) == [entries[0].url])
        bench.manager.addBatch(entries, folder: nil, categoryID: nil, start: .now, context: context)
        #expect(bench.manager.items.map(\.context.cookies) == ["session=1", nil, nil])
        #expect(bench.manager.items.allSatisfy { $0.context.sourcePage == bench.url("page") })
    }
}
