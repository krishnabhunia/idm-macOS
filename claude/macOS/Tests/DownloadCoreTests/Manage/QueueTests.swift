import Foundation
import Testing
@testable import DownloadCore

@MainActor
@Suite struct QueueTests {
    @Test func startingAQueueRunsWhatIsUnfinished() async {
        let bench = Bench()
        let queue = bench.manager.addQueue(named: " Night queue ")
        #expect(bench.manager.queue(queue)?.name == "Night queue")
        let ids = bench.add("a.zip", "b.zip", to: queue)
        bench.manager.pause([ids[1]])
        #expect(ids.allSatisfy { bench.state($0) == .notStarted })
        bench.manager.startQueue(queue)
        #expect(ids.allSatisfy { bench.state($0)?.isActive == true })
    }

    @Test func stoppingAQueuePausesItsFiles() async {
        let bench = Bench()
        var main = bench.manager.queues[0]
        main.simultaneous = 1
        bench.manager.update(main)
        let ids = bench.add("a.zip", "b.zip", to: main.id)
        let other = bench.add("c.zip")[0]
        await bench.receive("a.zip", 100)
        bench.manager.stopQueue(main.id)
        #expect(bench.state(ids[0]) == .paused)
        #expect(bench.state(ids[1]) == .notStarted)
        #expect(bench.state(other)?.isActive == true)
        #expect(bench.reports.isEmpty)
        bench.manager.startQueue(main.id)
        await bench.until("goes on", { bench.transfer.runs.contains { $0.checkpoint?.receivedBytes == 100 } })
    }

    @Test func aFinishedQueueReportsAndStops() async throws {
        let bench = Bench()
        let queue = bench.manager.addQueue(named: "Night queue")
        bench.add("a.zip", "b.zip", to: queue)
        bench.manager.startQueue(queue)
        await bench.finish("a.zip")
        #expect(bench.reports.isEmpty)
        await bench.fail("b.zip", .notFound)
        let report = try #require(bench.reports.first)
        #expect(report.queueName == "Night queue")
        #expect(report.rows.map(\.fileName) == ["a.zip", "b.zip"])
        #expect(report.failed.map(\.failure) == [.notFound])
        #expect(bench.manager.queue(queue)?.isRunning == false)
        bench.manager.retryFailed(report)
        await bench.finish("b.zip")
        #expect(bench.reports.last?.rows.map(\.fileName) == ["b.zip"])
        #expect(bench.reports.last?.failed.isEmpty == true)
    }

    @Test func theMainQueueKeepsRunning() async {
        let bench = Bench()
        bench.add("a.zip", to: DownloadQueue.mainID)
        await bench.finish("a.zip")
        #expect(bench.reports.count == 1)
        #expect(bench.manager.queues[0].isRunning)
        #expect(bench.state(bench.add("b.zip", to: DownloadQueue.mainID)[0])?.isActive == true)
    }

    @Test func movingFollowsTheNewQueue() {
        let bench = Bench()
        bench.manager.settings.simultaneousOutsideQueues = 1
        let night = bench.manager.addQueue(named: "Night queue")
        let ids = bench.add("a.zip", "b.zip")
        bench.manager.move([ids[1]], toQueue: night)
        #expect(bench.state(ids[1]) == .notStarted)
        #expect(bench.manager.items(inQueue: night).map(\.id) == [ids[1]])
        bench.manager.move([ids[1]], toQueue: DownloadQueue.mainID)
        #expect(bench.state(ids[1])?.isActive == true)
        bench.manager.move([ids[1]], toQueue: nil)
        #expect(bench.manager.item(ids[1])?.queueID == nil)
        #expect(bench.state(ids[1])?.isActive == true, "a running file is not interrupted")
    }

    @Test func deletingAQueueKeepsItsFiles() {
        let bench = Bench()
        let night = bench.manager.addQueue(named: "Night queue")
        bench.manager.settings.queueForLater = night
        let id = bench.add("a.zip", to: night)[0]
        bench.manager.deleteQueue(night)
        #expect(bench.manager.queues.map(\.id) == [DownloadQueue.mainID])
        #expect(bench.manager.item(id)?.queueID == nil)
        #expect(bench.state(id) == .notStarted)
        #expect(bench.manager.settings.queueForLater == nil)
        bench.manager.deleteQueue(DownloadQueue.mainID)
        #expect(bench.manager.queues.count == 1)
    }

    @Test func savingAnOldCopyDoesNotStopAQueue() {
        let bench = Bench()
        let night = bench.manager.addQueue(named: "Night queue")
        bench.add("a.zip", to: night)
        var copy = bench.manager.queue(night)!
        bench.manager.startQueue(night)
        copy.name = "Late queue"
        bench.manager.update(copy)
        #expect(bench.manager.queue(night)?.name == "Late queue")
        #expect(bench.manager.queue(night)?.isRunning == true)
    }

    @Test func startingAnEmptyQueueDoesNotLeaveItRunning() {
        let bench = Bench()
        let night = bench.manager.addQueue(named: "Night queue")
        bench.manager.startQueue(night)
        #expect(bench.manager.queue(night)?.isRunning == false)
        #expect(bench.state(bench.add("a.zip", to: night)[0]) == .notStarted)
    }

    @Test func aRunningFileMovedToAStoppedQueueIsStillTriedAgain() async {
        let bench = Bench()
        let night = bench.manager.addQueue(named: "Night queue")
        let id = bench.add("a.zip")[0]
        await bench.untilRunning("a.zip")
        bench.manager.move([id], toQueue: night)
        await bench.fail("a.zip", .noConnection)
        bench.pass(5)
        #expect(bench.state(id)?.isActive == true)
    }

    @Test func retryingAFileThatIsNowInAnotherQueue() async throws {
        let bench = Bench()
        let night = bench.manager.addQueue(named: "Night queue")
        let id = bench.add("a.zip", to: DownloadQueue.mainID)[0]
        await bench.fail("a.zip", .notFound)
        bench.manager.move([id], toQueue: night)
        bench.manager.retryFailed(try #require(bench.reports.first))
        #expect(bench.state(id)?.isActive == true)
        #expect(bench.manager.queue(night)?.isRunning == false)
    }

    @Test func theCountOfWaitingFilesIncludesHalfFetchedOnes() async {
        let bench = Bench()
        let night = bench.manager.addQueue(named: "Night queue")
        let ids = bench.add("a.zip") + bench.add("b.zip", to: night)
        bench.manager.resume([ids[1]])
        await bench.receive("a.zip", 80)
        await bench.receive("b.zip", 80)
        bench.manager.pause(Set(ids))
        #expect(bench.manager.waitingCount == 0, "nothing will start them")
        var queue = bench.manager.queue(night)!
        queue.schedule.startsAt = .init(1, 0)
        bench.manager.update(queue)
        #expect(bench.manager.waitingCount == 1)
    }

    // MARK: When everything has finished

    @Test func countsDownAndSleeps() async {
        let bench = Bench()
        bench.manager.settings.whenAllFinish = .sleep
        bench.add("a.zip", "b.zip")
        await bench.finish("a.zip")
        #expect(bench.manager.countdown == nil)
        await bench.finish("b.zip")
        #expect(bench.manager.countdown == FinishCountdown(action: .sleep, secondsLeft: 60, reports: []))
        for _ in 0..<59 { bench.pass(1) }
        #expect(bench.manager.countdown?.secondsLeft == 1)
        #expect(bench.system.actions.isEmpty)
        bench.pass(1)
        #expect(bench.system.actions == ["sleep"])
        #expect(bench.manager.countdown == nil)
        bench.pass(1)
        #expect(bench.system.actions == ["sleep"])
    }

    @Test func aSleepDuringTheCountdownDoesNotUseItUp() async {
        let bench = Bench()
        bench.manager.settings.whenAllFinish = .shutDown
        bench.add("a.zip")
        await bench.finish("a.zip")
        bench.pass(3 * 3600)
        #expect(bench.manager.countdown?.secondsLeft == 59)
    }

    @Test func theUserCanStayAwakeOrGoNow() async {
        let bench = Bench()
        bench.manager.settings.whenAllFinish = .quit
        bench.add("a.zip")
        await bench.finish("a.zip")
        bench.manager.cancelFinishAction()
        bench.pass(120)
        #expect(bench.system.actions.isEmpty)
        bench.add("b.zip")
        await bench.finish("b.zip")
        bench.manager.performFinishActionNow()
        #expect(bench.system.actions == ["quit"])
        #expect(bench.manager.countdown == nil)
    }

    @Test func aRefusedSleepEndsTheCountdown() async {
        let bench = Bench()
        bench.system.refuses = true
        bench.manager.settings.whenAllFinish = .sleep
        bench.add("a.zip")
        await bench.finish("a.zip")
        bench.manager.performFinishActionNow()
        #expect(bench.manager.countdown == nil)
        #expect(bench.system.actions.isEmpty)
    }

    @Test func aNewDownloadCancelsTheCountdown() async {
        let bench = Bench()
        bench.manager.settings.whenAllFinish = .shutDown
        bench.add("a.zip")
        await bench.finish("a.zip")
        #expect(bench.manager.countdown != nil)
        bench.add("b.zip")
        #expect(bench.manager.countdown == nil)
    }

    @Test func theFinishActionCountsForOneTime() async {
        let bench = Bench()
        bench.manager.settings.whenAllFinish = .shutDown
        bench.add("a.zip")
        await bench.finish("a.zip")
        bench.manager.performFinishActionNow()
        #expect(bench.system.actions == ["shutDown"])
        await bench.relaunch(at: "2026-12-03 09:00")
        #expect(bench.manager.settings.whenAllFinish == .nothing)
        bench.add("b.zip")
        await bench.finish("b.zip")
        #expect(bench.manager.countdown == nil)
    }

    @Test func leavingTheMacOnStopsTheCountdown() async {
        let bench = Bench()
        bench.manager.settings.whenAllFinish = .shutDown
        bench.add("a.zip")
        await bench.finish("a.zip")
        bench.manager.settings.connections = 3
        #expect(bench.manager.countdown?.action == .shutDown)
        bench.manager.settings.whenAllFinish = .nothing
        #expect(bench.manager.countdown == nil)
    }

    @Test func theActionOfAQueueOutlivesTheSetting() async {
        let bench = Bench()
        var main = bench.manager.queues[0]
        main.whenDone = .sleep
        bench.manager.update(main)
        bench.manager.settings.whenAllFinish = .shutDown
        bench.add("a.zip", to: main.id)
        await bench.finish("a.zip")
        #expect(bench.manager.countdown?.action == .shutDown)
        bench.manager.settings.whenAllFinish = .nothing
        #expect(bench.manager.countdown?.action == .sleep)
    }

    @Test func anOpenQuestionKeepsTheMacOn() async {
        let bench = Bench(asks: true)
        bench.manager.settings.whenAllFinish = .shutDown
        bench.add("a.zip")
        let pending = await bench.manager.propose(bench.url("b.zip"))
        await bench.receive("b.zip", 500)
        await bench.finish("a.zip")
        #expect(bench.manager.countdown == nil)
        #expect(bench.system.isAwake, "it is still being fetched")
        bench.manager.discard(pending.id)
        await bench.until("stopped", { bench.manager.runs.isEmpty })
        #expect(!bench.system.isAwake)
    }

    @Test func aNewQuestionCancelsTheCountdown() async {
        let bench = Bench(asks: true)
        bench.manager.settings.whenAllFinish = .sleep
        bench.add("a.zip")
        await bench.finish("a.zip")
        #expect(bench.manager.countdown != nil)
        await bench.manager.propose(bench.url("b.zip"))
        bench.pass(1)
        #expect(bench.manager.countdown == nil)
    }

    @Test func aFileForAQueueThatKeepsTheMacAwakeCancelsTheCountdown() async {
        let bench = Bench()
        bench.manager.settings.whenAllFinish = .shutDown
        let night = bench.manager.addQueue(named: "Night queue")
        var queue = bench.manager.queue(night)!
        queue.schedule.startsAt = .init(1, 0)
        queue.keepsAwakeUntilRun = true
        bench.manager.update(queue)
        bench.add("a.zip")
        await bench.finish("a.zip")
        bench.add("n.zip", to: night)
        bench.pass(1)
        #expect(bench.manager.countdown == nil)
    }

    @Test func aQueueThatHasJustRunDoesNotCancelItsCountdown() async {
        let bench = Bench()
        let night = bench.manager.addQueue(named: "Night queue")
        var queue = bench.manager.queue(night)!
        queue.schedule.startsAt = .init(1, 0)
        queue.keepsAwakeUntilRun = true
        queue.retries = 0
        queue.whenDone = .sleep
        bench.manager.update(queue)
        bench.add("n.zip", to: night)
        bench.go(to: "2026-12-03 01:00")
        await bench.fail("n.zip", .noConnection)
        bench.pass(1)
        #expect(bench.manager.countdown?.secondsLeft == 59)
    }

    @Test func pausingTheLastDownloadIsNotFinishing() async {
        let bench = Bench()
        bench.manager.settings.whenAllFinish = .sleep
        let ids = bench.add("a.zip", "b.zip")
        await bench.finish("a.zip")
        bench.manager.pause([ids[1]])
        bench.pass(1)
        #expect(bench.manager.countdown == nil)
    }

    @Test func aQueueWaitsForDownloadsInOtherQueues() async throws {
        let bench = Bench()
        let night = bench.manager.addQueue(named: "Night queue")
        var queue = bench.manager.queue(night)!
        queue.whenDone = .sleep
        bench.manager.update(queue)
        bench.add("a.zip", to: night)
        bench.add("b.zip", to: DownloadQueue.mainID)
        bench.manager.startQueue(night)
        await bench.finish("a.zip")
        #expect(bench.reports.count == 1)
        #expect(bench.manager.countdown == nil)
        await bench.finish("b.zip")
        let countdown = try #require(bench.manager.countdown)
        #expect(countdown.action == .sleep)
        #expect(countdown.reports.map(\.queueName) == ["Night queue", "Main queue"])
    }

    @Test func theMacDoesNotSleepBeforeAQueueItMustStayAwakeFor() async {
        let bench = Bench()
        bench.manager.settings.whenAllFinish = .sleep
        let night = bench.manager.addQueue(named: "Night queue")
        var queue = bench.manager.queue(night)!
        queue.schedule.startsAt = .init(1, 0)
        queue.keepsAwakeUntilRun = true
        bench.manager.update(queue)
        bench.add("n.zip", to: night)
        bench.add("a.zip")
        await bench.finish("a.zip")
        #expect(bench.manager.countdown == nil)
        bench.go(to: "2026-12-03 01:00")
        await bench.finish("n.zip")
        #expect(bench.manager.countdown?.action == .sleep)
    }

    @Test func theMoreFarReachingActionWins() {
        #expect(FinishAction.quit.orStronger(.shutDown) == .shutDown)
        #expect(FinishAction.sleep.orStronger(.quit) == .sleep)
        #expect(FinishAction.nothing.orStronger(.nothing) == .nothing)
    }

    @Test func filesThatWaitedForAStartTimeStartWhenItIsTakenAway() async throws {
        let bench = Bench()
        var main = try #require(bench.manager.queue(DownloadQueue.mainID))
        main.schedule.startsAt = .init(1, 0)
        bench.manager.update(main)
        let id = bench.add("a.zip", to: main.id)[0]
        #expect(bench.state(id) == .notStarted)
        main.schedule.startsAt = nil
        bench.manager.update(main)
        await bench.untilRunning("a.zip")
    }

    @Test(arguments: [true, false]) func aNewFileWaitsForTheNextNightAfterTheLastOneWasStopped(pauses: Bool) async throws {
        let bench = Bench()
        let night = bench.manager.addQueue(named: "Night")
        var queue = try #require(bench.manager.queue(night))
        queue.schedule.startsAt = .init(1, 0)
        bench.manager.update(queue)
        let id = bench.add("a.zip", to: night)[0]
        bench.go(to: "2026-12-03 01:00")
        await bench.untilRunning("a.zip")
        if pauses { bench.manager.pause([id]) } else { bench.manager.remove([id], movesFilesToTrash: false) }
        await bench.settle()
        bench.go(to: "2026-12-03 14:00")
        let new = bench.add("b.zip", to: night)[0]
        await bench.settle()
        #expect(bench.state(new) == .notStarted)
        bench.go(to: "2026-12-04 01:00")
        await bench.untilRunning("b.zip")
    }

    @Test(arguments: [true, false]) func theMacIsShutDownAfterAnOpenQuestionIsAnswered(cancels: Bool) async {
        let bench = Bench()
        bench.add("a.zip")
        bench.manager.settings.whenAllFinish = .shutDown
        bench.manager.settings.showsFileInfo = true
        bench.manager.settings.fetchesWhileFileInfoIsOpen = false
        await bench.untilRunning("a.zip")
        let open = await bench.manager.propose(bench.url("b.zip"))
        await bench.finish("a.zip")
        bench.pass(1)
        #expect(bench.manager.countdown == nil)
        if cancels { bench.manager.discard(open.id) } else { await bench.manager.confirm(open, start: .later(queue: nil)) }
        await bench.settle()
        #expect(bench.manager.countdown?.action == .shutDown)
    }
}

@MainActor
@Suite struct LimitTests {
    private func settled(_ bench: Bench) async { await bench.manager.limitsTask?.value }

    @Test func offMeansNoLimit() async {
        let bench = Bench()
        #expect(bench.manager.limitStatus == .off)
        bench.manager.settings.speed = SpeedLimits(isOn: true, limitsTotal: false, limitsEach: false)
        #expect(bench.manager.limitStatus == .off)
    }

    @Test func totalAndEachReachTheLimiter() async {
        let bench = Bench()
        let ids = bench.add("a.zip", "b.zip")
        bench.manager.settings.speed = SpeedLimits(isOn: true, total: 1000, limitsEach: true, each: 500)
        #expect(bench.manager.limitStatus == .on(total: 1000, each: 500, until: nil))
        bench.manager.setSpeedLimit(80, keepsAfterPause: true, for: ids[0])
        await settled(bench)
        #expect(await bench.limiter.total == 1000)
        #expect(await bench.limiter.each == [ids[0]: 80, ids[1]: 500])
        bench.manager.settings.speed.isOn = false
        await settled(bench)
        #expect(await bench.limiter.total == nil)
        #expect(await bench.limiter.each == [ids[0]: 80], "a limit of its own does not need the switch")
        await bench.finish("a.zip")
        await settled(bench)
        #expect(await bench.limiter.each == [:])
    }

    @Test func limitsFollowTheClock() async {
        let bench = Bench(now: "2026-12-02 08:59")
        bench.manager.settings.speed = SpeedLimits(isOn: true, total: 1000, onlyBetween: true, from: .init(9, 0), until: .init(18, 0))
        #expect(bench.manager.limitStatus == .startsAt(.init(9, 0)))
        await settled(bench)
        #expect(await bench.limiter.total == nil)
        bench.go(to: "2026-12-02 09:00")
        #expect(bench.manager.limitStatus == .on(total: 1000, each: nil, until: .init(18, 0)))
        await settled(bench)
        #expect(await bench.limiter.total == 1000)
        bench.go(to: "2026-12-02 18:00")
        await settled(bench)
        #expect(await bench.limiter.total == nil)
    }
}
