import Foundation
import Testing
@testable import DownloadCore

@MainActor
@Suite struct RunningTests {
    @Test func finishingMovesTheFileAndMarksIt() async throws {
        let bench = Bench()
        let id = bench.add("a.zip")[0]
        await bench.receive("a.zip", 400)
        #expect(!bench.fileExists("Compressed/a.zip"), "unfinished files stay out of Downloads")
        #expect(bench.partExists(id))
        #expect(bench.manager.totalBytesPerSecond == 100)
        #expect(bench.manager.secondsLeft(id) == 6)
        #expect(bench.manager.activeCount == 1)
        bench.clock.now += 20
        await bench.finish("a.zip")
        let item = try #require(bench.manager.item(id))
        #expect(item.state == .finished)
        #expect(item.dateFinished == bench.clock.now)
        #expect(item.totalBytes == 1000 && item.receivedBytes == 1000)
        #expect(bench.fileExists("Compressed/a.zip"))
        #expect(!bench.partExists(id))
        #expect(bench.system.marked == ["\(id).part", "a.zip"], "marked before it reaches the folder, too")
        #expect(bench.events(of: id) == ["started", "finished"])
        #expect(bench.manager.progress.isEmpty)
        #expect(bench.manager.secondsLeft(id) == nil)
    }

    @Test func neverOverwritesAFile() async throws {
        let bench = Bench()
        try bench.write("Compressed/a.zip")
        let id = bench.add("a.zip")[0]
        await bench.finish("a.zip")
        #expect(bench.manager.item(id)?.fileName == "a (2).zip")
        #expect(bench.fileExists("Compressed/a (2).zip"))
        #expect(try Data(contentsOf: bench.downloads.appendingPathComponent("Compressed/a.zip")) == Data("old".utf8))
    }

    @Test func aFolderThatCannotBeMadeKeepsTheData() async throws {
        let bench = Bench()
        try bench.write("Compressed") // A file where the folder should be.
        let id = bench.add("a.zip")[0]
        await bench.finish("a.zip")
        guard case .failed(.cannotWrite) = bench.state(id) else { Issue.record("\(String(describing: bench.state(id)))"); return }
        #expect(bench.partExists(id))
        try bench.manager.changeFolder(id, to: bench.downloads.appendingPathComponent("Other"))
        bench.manager.resume([id])
        await bench.until("finished", { bench.state(id) == .finished })
        #expect(bench.transfer.runs.count == 1, "only the move is tried again")
        #expect(bench.fileExists("Other/a.zip"))
    }

    @Test func replacingKeepsTheOldFileWhenTheNewOneCannotBePutThere() async throws {
        let bench = Bench()
        let old = bench.add("a.pdf")[0]
        await bench.finish("a.pdf")
        bench.manager.settings.showsFileInfo = true
        let pending = await bench.manager.propose(bench.url("a.pdf"))
        var new = try #require(bench.manager.resolveDuplicate(pending.id, choice: .replace, always: false))
        try bench.write("Blocked") // A file where the folder should be.
        new.folder = bench.downloads.appendingPathComponent("Blocked", isDirectory: true)
        let id = try #require(await bench.manager.confirm(new, start: .now))
        await bench.until("runs", { bench.state(id) == .downloading && bench.transfer.isRunning(bench.address("a.pdf")) })
        bench.transfer.finish(bench.address("a.pdf"))
        await bench.until("failed", { bench.state(id)?.isFailed == true && bench.manager.runs.isEmpty })
        #expect(bench.state(old) == .finished)
        #expect(bench.system.trashed.isEmpty)
        #expect(bench.fileExists("Documents/a.pdf"))
        try bench.manager.changeFolder(id, to: bench.downloads.appendingPathComponent("Documents"))
        bench.manager.resume([id])
        await bench.until("finished", { bench.state(id) == .finished })
        #expect(bench.manager.item(old) == nil)
        #expect(bench.system.trashed == ["a.pdf"])
        #expect(bench.manager.item(id)?.fileName == "a.pdf")
    }

    @Test func opensTheFileWhenAsked() async {
        let bench = Bench()
        let id = bench.add("a.zip")[0]
        bench.manager.setCompletion(CompletionOptions(openFile: true), for: id)
        await bench.finish("a.zip")
        #expect(bench.system.opened == ["a.zip"])
    }

    @Test func limitsFilesOutsideQueues() async {
        let bench = Bench()
        bench.manager.settings.simultaneousOutsideQueues = 2
        let ids = bench.add("a.zip", "b.zip", "c.zip")
        #expect(ids.map { bench.state($0)!.isActive } == [true, true, false])
        #expect(bench.state(ids[2]) == .waiting)
        await bench.finish("a.zip")
        #expect(bench.state(ids[2])?.isActive == true)
        bench.manager.settings.simultaneousOutsideQueues = 3
        bench.add("d.zip")
        #expect(bench.manager.activeCount == 3)
    }

    @Test func limitsFilesPerQueueInTheirOrder() async {
        let bench = Bench()
        var main = bench.manager.queues[0]
        main.simultaneous = 1
        bench.manager.update(main)
        let ids = bench.add("a.zip", "b.zip", "c.zip", to: main.id)
        #expect(ids.map { bench.state($0)!.isActive } == [true, false, false])
        bench.manager.reorder(queue: main.id, itemIDs: [ids[0], ids[2], ids[1]])
        await bench.finish("a.zip")
        #expect(bench.state(ids[1]) == .waiting)
        #expect(bench.state(ids[2])?.isActive == true)
        #expect(bench.manager.item(ids[0])?.queueID == nil, "a finished file leaves its queue")
    }

    @Test func aFileStartedByHandDoesNotWaitForItsTurn() async {
        let bench = Bench()
        var main = bench.manager.queues[0]
        main.simultaneous = 1
        bench.manager.update(main)
        let night = bench.manager.addQueue(named: "Night queue")
        let ids = bench.add("a.zip", "b.zip", "c.zip", to: main.id) + bench.add("n.zip", to: night)
        bench.manager.resume([ids[1], ids[3]])
        #expect(ids.map { bench.state($0)!.isActive } == [true, true, false, true])
        #expect(bench.manager.queue(night)?.isRunning == false)
        await bench.finish("a.zip")
        #expect(bench.state(ids[2]) == .waiting, "b still takes the only place")
    }

    // MARK: Connections

    @Test func connectionsComeFromTheFileThenTheServerThenSettings() async {
        let bench = Bench()
        bench.manager.settings.connections = 6
        bench.add("a.zip")
        bench.manager.settings.serverRules = [ServerRule(host: "*.org", connections: 4), ServerRule(host: "example.org", connections: 2)]
        bench.add("b.zip")
        await bench.untilRunning("a.zip")
        await bench.untilRunning("b.zip")
        let runs = Dictionary(uniqueKeysWithValues: bench.transfer.runs.map { ($0.url.lastPathComponent, $0.connections) })
        #expect(runs == ["a.zip": 6, "b.zip": 2])
    }

    @Test func aNewNumberOfConnectionsTakesEffectAtOnce() async {
        let bench = Bench()
        let id = bench.add("a.zip")[0]
        await bench.receive("a.zip", 300)
        bench.manager.setConnections(1, for: id)
        await bench.until("runs again", { bench.transfer.runs.count == 2 && bench.state(id) == .downloading })
        #expect(bench.transfer.runs[1].connections == 1)
        #expect(bench.transfer.runs[1].checkpoint?.receivedBytes == 300)
        #expect(bench.events(of: id) == ["started"])
    }

    // MARK: Failures

    @Test func waitsAndTriesAgainAfterATemporaryFailure() async {
        let bench = Bench()
        let id = bench.add("a.zip")[0]
        await bench.receive("a.zip", 200)
        await bench.fail("a.zip", .noConnection)
        #expect(bench.state(id) == .retrying(attempt: 1, of: 10, next: bench.clock.now + 5, reason: .noConnection))
        #expect(bench.manager.waitingCount == 1)
        bench.pass(4)
        #expect(bench.state(id)?.isActive == false)
        bench.pass(1)
        await bench.untilRunning("a.zip")
        #expect(bench.transfer.runs[1].checkpoint?.receivedBytes == 200)
        #expect(bench.events(of: id) == ["started"], "its window is not opened again")
        await bench.finish("a.zip")
        #expect(bench.state(id) == .finished)
    }

    @Test func givesUpAfterTheRetriesOfTheQueue() async {
        let bench = Bench()
        var main = bench.manager.queues[0]
        main.retries = 2
        bench.manager.update(main)
        let id = bench.add("a.zip", to: main.id)[0]
        for _ in 0..<2 {
            await bench.fail("a.zip", .serverError(status: 503))
            bench.pass(5)
        }
        await bench.fail("a.zip", .serverError(status: 503))
        #expect(bench.state(id) == .failed(.serverError(status: 503)))
        #expect(bench.events(of: id) == ["started", "failed"])
        #expect(bench.reports.first?.failed.first?.tries == 3)
        #expect(bench.manager.failedCount == 1)
    }

    @Test func progressGivesNewTries() async {
        let bench = Bench()
        var main = bench.manager.queues[0]
        main.retries = 1
        bench.manager.update(main)
        let id = bench.add("a.zip", to: main.id)[0]
        for bytes in [Int64(100), 200, 300] {
            await bench.receive("a.zip", bytes)
            await bench.fail("a.zip", .timedOut)
            #expect(bench.state(id) == .retrying(attempt: 1, of: 1, next: bench.clock.now + 5, reason: .timedOut))
            bench.pass(5)
        }
    }

    @Test func aRefusedURLThatWorkedBeforeHasExpired() async {
        let bench = Bench()
        let ids = bench.add("a.zip", "b.zip")
        await bench.receive("a.zip", 200)
        await bench.fail("a.zip", .forbidden)
        #expect(bench.state(ids[0]) == .urlExpired)
        #expect(bench.events(of: ids[0]) == ["started", "urlExpired"])
        #expect(bench.partExists(ids[0]))
        await bench.fail("b.zip", .notFound)
        #expect(bench.state(ids[1]) == .failed(.notFound))
        #expect(bench.events(of: ids[1]) == ["started", "failed"])
    }

    @Test func aURLFromABrowserExpiresEvenWithoutData() async {
        let bench = Bench()
        let entry = bench.manager.batchEntry(for: bench.url("a.zip"))
        let id = bench.manager.addBatch([entry], folder: nil, categoryID: nil, start: .now, context: .init(sourcePage: bench.url("page")))[0]
        await bench.fail("a.zip", .notFound)
        #expect(bench.state(id) == .urlExpired)
    }

    @Test func aRefusedLoginAsksForOne() async {
        let bench = Bench()
        let id = bench.add("a.zip")[0]
        await bench.fail("a.zip", .loginRefused(realm: nil))
        #expect(bench.state(id) == .failed(.loginRefused(realm: nil)))
        #expect(bench.events(of: id) == ["started", "loginNeeded"])
        bench.manager.provideLogin(Credential(userName: "reader", password: "pw"), for: id, saves: true)
        await bench.untilRunning("a.zip")
        #expect(bench.transfer.runs[1].credential?.password == "pw")
        #expect(bench.manager.logins.map(\.userName) == ["reader"])
        #expect(bench.manager.item(id)?.loginID == bench.manager.logins[0].id)
    }

    @Test func aChangedFileKeepsTheOldData() async {
        let bench = Bench()
        let id = bench.add("a.zip")[0]
        await bench.receive("a.zip", 200)
        await bench.fail("a.zip", .fileChanged(newSize: 1100))
        #expect(bench.state(id) == .paused)
        #expect(bench.events(of: id) == ["started", "cannotResume 1100"])
        #expect(bench.partExists(id))
        #expect(bench.manager.item(id)?.receivedBytes == 200)
    }

    @Test func tooLittleSpaceIsFoundBeforeFetching() async {
        let bench = Bench()
        bench.system.free = 310
        let id = bench.add("a.zip")[0]
        await bench.until("failed", { bench.state(id)?.isFailed == true && bench.manager.runs.isEmpty })
        #expect(bench.state(id) == .failed(.diskFull(needed: 1000, available: 310)))
        bench.system.free = 5000
        bench.manager.resume([id])
        await bench.finish("a.zip")
        #expect(bench.state(id) == .finished)
    }

    @Test func tooLittleSpaceIsAlsoFoundForAFileThatWasFetchedWhileAsking() async throws {
        let bench = Bench(asks: true)
        let pending = await bench.manager.propose(bench.url("a.zip"))
        await bench.receive("a.zip", 300)
        bench.system.free = 10
        let id = try #require(await bench.manager.confirm(pending, start: .now))
        #expect(bench.state(id) == .failed(.diskFull(needed: 700, available: 10)))
        #expect(bench.events(of: id) == ["failed"])
        await bench.until("stopped", { bench.manager.runs.isEmpty })
        #expect(bench.manager.item(id)?.checkpoint?.receivedBytes == 300)
        #expect(bench.partExists(id))
    }

    // MARK: Another disk

    /// The startup disk has 310 bytes left when 400 of 1000 are there.
    private func fullDisk(_ bench: Bench) async -> UUID {
        let id = bench.add("a.zip")[0]
        await bench.receive("a.zip", 400)
        bench.system.free = 310
        await bench.fail("a.zip", .diskFull(needed: 600, available: 310))
        return id
    }
    private func names(_ folder: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }

    @Test func anotherFolderSolvesAFullStartupDisk() async throws {
        let bench = Bench()
        let disk = try SecondVolume()
        defer { disk.remove() }
        bench.system.secondDisk = disk.folder
        let other = disk.folder.appendingPathComponent("manager-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: other) }
        bench.system.freeOnSecondDisk = 5000
        let id = await fullDisk(bench)
        try bench.manager.changeFolder(id, to: other)
        bench.manager.resume([id])
        await bench.until("goes on", { bench.transfer.runs.count == 2 && bench.state(id) == .downloading })
        let run = bench.transfer.runs[1]
        #expect(run.checkpoint?.receivedBytes == 400)
        #expect(run.partFile.path.hasPrefix(other.path + "/."), "hidden, next to where the file will be")
        #expect(try Data(contentsOf: run.partFile).count == 400, "the part came along")
        #expect(names(bench.manager.partsFolder).isEmpty)
        #expect(bench.events(of: id) == ["started", "failed", "started"])

        await bench.relaunch()
        await bench.untilRunning("a.zip")
        #expect(bench.transfer.runs[2].partFile == run.partFile)
        #expect(bench.transfer.runs[2].checkpoint?.receivedBytes == 400)
        await bench.finish("a.zip")
        #expect(bench.state(id) == .finished)
        #expect(names(other) == ["a.zip"], "the hidden folder is gone")
    }

    @Test func aDiskThatIsFullTooKeepsThePart() async throws {
        let bench = Bench()
        let disk = try SecondVolume()
        defer { disk.remove() }
        bench.system.secondDisk = disk.folder
        let other = disk.folder.appendingPathComponent("manager-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: other) }
        bench.system.freeOnSecondDisk = 900
        let id = await fullDisk(bench)
        try bench.manager.changeFolder(id, to: other)
        bench.manager.resume([id])
        await bench.until("failed again", { bench.state(id)?.isFailed == true && bench.manager.runs.isEmpty })
        #expect(bench.state(id) == .failed(.diskFull(needed: 1000, available: 900)))
        #expect(bench.partExists(id))
        #expect(bench.manager.item(id)?.checkpoint?.receivedBytes == 400)
        bench.system.freeOnSecondDisk = 5000
        bench.manager.resume([id])
        await bench.until("goes on", { bench.transfer.runs.count == 2 && bench.state(id) == .downloading })
        #expect(bench.transfer.runs[1].checkpoint?.receivedBytes == 400)
        bench.manager.remove([id], movesFilesToTrash: false)
        await bench.until("deleted", { bench.manager.runs.isEmpty && names(other).isEmpty })
    }

    @Test func aPartThatCannotMoveIsKept() async throws {
        let bench = Bench()
        let disk = try SecondVolume()
        defer { disk.remove() }
        bench.system.secondDisk = disk.folder
        let other = disk.folder.appendingPathComponent("manager-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: other) }
        bench.system.freeOnSecondDisk = 5000
        let id = await fullDisk(bench)
        try bench.manager.changeFolder(id, to: other)
        // A file where the hidden folder should be.
        try Data().write(to: other.appendingPathComponent(DownloadManager.hiddenPartsName))
        bench.manager.resume([id])
        await bench.until("failed again", { bench.state(id)?.isFailed == true && bench.manager.runs.isEmpty })
        guard case .failed(.cannotWrite) = bench.state(id) else { Issue.record("\(String(describing: bench.state(id)))"); return }
        #expect(bench.partExists(id))
        #expect(bench.manager.item(id)?.receivedBytes == 400)
    }

    @Test func aMissingDiskDoesNotStartFromZero() async throws {
        let bench = Bench()
        let disk = try SecondVolume()
        defer { disk.remove() }
        bench.system.secondDisk = disk.folder
        let other = disk.folder.appendingPathComponent("manager-\(UUID())", isDirectory: true)
        let away = disk.folder.appendingPathComponent("manager-\(UUID())", isDirectory: true)
        defer { for folder in [other, away] { try? FileManager.default.removeItem(at: folder) } }
        bench.system.freeOnSecondDisk = 5000
        let id = await fullDisk(bench)
        try bench.manager.changeFolder(id, to: other)
        bench.manager.resume([id])
        await bench.until("goes on", { bench.transfer.runs.count == 2 && bench.state(id) == .downloading })
        bench.manager.pause([id])
        await bench.until("stopped", { bench.manager.runs.isEmpty })
        try FileManager.default.moveItem(at: other, to: away)
        bench.manager.resume([id])
        await bench.until("failed", { bench.state(id)?.isFailed == true && bench.manager.runs.isEmpty })
        #expect(bench.manager.item(id)?.checkpoint?.receivedBytes == 400)
        try FileManager.default.moveItem(at: away, to: other)
        bench.manager.resume([id])
        await bench.untilRunning("a.zip")
        #expect(bench.transfer.runs[2].checkpoint?.receivedBytes == 400)
    }

    @Test func onlyAFullStartupDiskMovesThePart() async throws {
        let bench = Bench()
        let disk = try SecondVolume()
        defer { disk.remove() }
        bench.system.secondDisk = disk.folder
        let other = disk.folder.appendingPathComponent("manager-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: other) }
        let id = await fullDisk(bench)
        bench.system.free = 5000
        try bench.manager.changeFolder(id, to: other)
        bench.manager.resume([id])
        await bench.until("goes on", { bench.transfer.runs.count == 2 && bench.state(id) == .downloading })
        #expect(bench.transfer.runs[1].partFile == bench.transfer.runs[0].partFile)
        await bench.finish("a.zip")
        #expect(names(other) == ["a.zip"])
    }

    // MARK: Streams

    private func addStream(_ bench: Bench, title: String = "Lecture 8: v1.2") async throws -> UUID {
        let playlist = bench.url("video.m3u8")
        let variant = MediaVariant(id: "1080", label: "1080p MP4", container: "mp4", size: 1900, sizeIsEstimate: true, source: .hls(video: playlist, audio: nil))
        bench.media.set(FoundMedia(title: title, variants: [variant]), for: bench.url("master.m3u8"))
        let found = try #require(await bench.manager.report(MediaReport(url: bench.url("master.m3u8"), title: title)))
        await bench.manager.proposeMedia(found.id, variantID: "1080")
        await bench.until("stream runs", { bench.media.requests.count == 1 })
        return try #require(bench.manager.items.first?.id)
    }

    @Test func aStreamIsJoinedAndMayChangeItsType() async throws {
        let bench = Bench()
        let id = try await addStream(bench)
        let request = bench.media.requests[0]
        #expect(request.workFolder.lastPathComponent == "\(id)")
        #expect(request.plan.container == "mp4")
        var plan = request.plan
        plan.videoPieces = 540
        plan.videoPiecesDone = 212
        bench.media.send(.progress(plan, received: 700, estimatedTotal: 1900, bytesPerSecond: 50))
        await bench.until("progress", { bench.manager.item(id)?.receivedBytes == 700 })
        #expect(bench.manager.item(id)?.media?.videoPiecesDone == 212)
        #expect(bench.manager.item(id)?.sizeIsEstimate == true)
        #expect(bench.manager.secondsLeft(id) == 24)
        bench.media.send(.joining)
        await bench.until("joining", { bench.state(id) == .joining })
        bench.media.finish(as: "ts")
        await bench.until("finished", { bench.state(id) == .finished })
        let item = try #require(bench.manager.item(id))
        #expect(item.fileName == "Lecture 8_ v1.2.ts")
        #expect(item.totalBytes == 500 && !item.sizeIsEstimate)
        #expect(bench.fileExists("Video/Lecture 8_ v1.2.ts"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: bench.manager.partsFolder.path).isEmpty)
    }

    @Test func aPausedStreamKeepsItsPieces() async throws {
        let bench = Bench()
        let id = try await addStream(bench)
        bench.manager.pause([id])
        await bench.until("stopped", { bench.manager.runs.isEmpty })
        #expect(bench.state(id) == .paused)
        #expect(FileManager.default.fileExists(atPath: bench.media.requests[0].workFolder.path))
        bench.manager.resume([id])
        await bench.until("runs again", { bench.media.requests.count == 2 })
    }

    @Test func aRefusedStreamSimplyFails() async throws {
        let bench = Bench()
        let id = try await addStream(bench)
        bench.media.fail(.forbidden)
        await bench.until("failed", { bench.state(id) == .failed(.forbidden) })
        #expect(await bench.manager.refreshURL(id, with: bench.url("new.m3u8")) == .failed(.unsupportedMedia("a stream can't go on from a new URL")))
    }

    @Test func aFileThatCannotGetItsNameOnAnotherDiskIsNotFetchedAgain() async throws {
        let bench = Bench()
        let disk = try SecondVolume()
        defer { disk.remove() }
        let other = disk.folder.appendingPathComponent("manager-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: other) }
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        // `unique` does not see a link that leads nowhere, but it is in the way.
        try FileManager.default.createSymbolicLink(atPath: other.appendingPathComponent("a.zip").path, withDestinationPath: "/nowhere/x")
        let id = bench.manager.addBatch([bench.manager.batchEntry(for: bench.url("a.zip"))], folder: other, categoryID: nil, start: .now)[0]
        await bench.finish("a.zip")
        await bench.until("failed", { bench.state(id)?.isFailed == true && bench.manager.runs.isEmpty })
        #expect(bench.partExists(id))
        #expect(try FileManager.default.contentsOfDirectory(atPath: other.path) == ["a.zip"], "no hidden copy stays behind")
    }
}
