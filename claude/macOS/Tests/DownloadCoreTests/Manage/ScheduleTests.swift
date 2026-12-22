import Foundation
import Testing
@testable import DownloadCore

@Suite struct QueueWindowTests {
    private let calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }()
    private func date(_ text: String) async -> Date { await Bench.date(text, calendar) }

    @Test func aStopBeforeTheStartMeansTheNextMorning() async throws {
        let schedule = QueueSchedule(startsAt: .init(23, 0), stopsAt: .init(6, 0))
        let window = try #require(schedule.latestWindow(at: await date("2026-12-03 05:59"), calendar: calendar))
        #expect(window == QueueWindow(start: await date("2026-12-02 23:00"), end: await date("2026-12-03 06:00")))
        #expect(window.contains(await date("2026-12-03 05:59")))
        #expect(!window.contains(await date("2026-12-03 06:00")))
    }

    @Test func onlyTheChosenDaysCount() async {
        // 2 December 2026 is a Wednesday, 4. Friday is 6.
        let schedule = QueueSchedule(startsAt: .init(1, 0), stopsAt: .init(6, 0), days: [6])
        #expect(schedule.nextStart(after: await date("2026-12-02 12:00"), calendar: calendar) == (await date("2026-12-04 01:00")))
        #expect(schedule.nextStart(after: await date("2026-12-04 01:00"), calendar: calendar) == (await date("2026-12-11 01:00")))
        #expect(schedule.latestWindow(at: await date("2026-12-02 12:00"), calendar: calendar)?.start == (await date("2026-11-27 01:00")))
    }

    @Test func withoutDaysOrStartNothingRuns() async {
        let now = await date("2026-12-02 12:00")
        #expect(QueueSchedule(startsAt: .init(1, 0), days: []).nextStart(after: now, calendar: calendar) == nil)
        #expect(QueueSchedule(stopsAt: .init(1, 0)).nextStart(after: now, calendar: calendar) == nil)
    }

    @Test func aStopWithoutAStartStillStops() async {
        let schedule = QueueSchedule(stopsAt: .init(6, 0))
        #expect(schedule.stops(after: await date("2026-12-02 05:59"), upTo: await date("2026-12-02 06:00"), calendar: calendar))
        #expect(!schedule.stops(after: await date("2026-12-02 06:00"), upTo: await date("2026-12-02 23:00"), calendar: calendar))
    }

    @Test func clockChangesDoNotMoveTheTimes() async {
        // Clocks go forward on 29 March 2026 at 02:00 and back on 25 October 2026 at 03:00.
        let night = QueueSchedule(startsAt: .init(1, 0), stopsAt: .init(6, 0))
        let spring = night.latestWindow(at: await date("2026-03-29 05:00"), calendar: calendar)
        #expect(spring?.end.map { $0.timeIntervalSince(spring!.start) } == 14_400.0)
        let autumn = night.latestWindow(at: await date("2026-10-25 05:00"), calendar: calendar)
        #expect(autumn?.end.map { $0.timeIntervalSince(autumn!.start) } == 21_600.0)
        #expect(night.nextStart(after: await date("2026-10-25 01:00"), calendar: calendar) == (await date("2026-10-26 01:00")))
    }

    @Test func aTimeThatIsSkippedInSpringRunsAtTheNextOne() async {
        let schedule = QueueSchedule(startsAt: .init(2, 30), stopsAt: .init(6, 0))
        #expect(schedule.nextStart(after: await date("2026-03-29 00:30"), calendar: calendar) == (await date("2026-03-29 03:00")))
    }

    @Test func limitHoursWorkOverMidnight() async {
        var limits = SpeedLimits(isOn: true, onlyBetween: true, from: .init(22, 0), until: .init(6, 0))
        #expect(limits.applies(at: await date("2026-12-02 23:00"), calendar: calendar))
        #expect(limits.applies(at: await date("2026-12-02 05:59"), calendar: calendar))
        #expect(!limits.applies(at: await date("2026-12-02 06:00"), calendar: calendar))
        limits.from = .init(9, 0)
        limits.until = .init(18, 0)
        #expect(limits.applies(at: await date("2026-12-02 09:00"), calendar: calendar))
        #expect(!limits.applies(at: await date("2026-12-02 18:00"), calendar: calendar))
        limits.until = limits.from
        #expect(limits.applies(at: await date("2026-12-02 03:00"), calendar: calendar))
    }
}

/// The night queue of board B7: every day from 01:00 to 06:00.
@MainActor
@Suite struct SchedulerTests {
    private func night(_ bench: Bench, stops: Bool = true, _ body: (inout DownloadQueue) -> Void = { _ in }) -> UUID {
        let id = bench.manager.addQueue(named: "Night queue")
        var queue = bench.manager.queue(id)!
        queue.schedule = .init(startsAt: .init(1, 0), stopsAt: stops ? .init(6, 0) : nil)
        body(&queue)
        bench.manager.update(queue)
        return id
    }

    @Test func startsAndStopsAtItsTimes() async {
        let bench = Bench()
        let queue = night(bench)
        let file = bench.add("a.zip", to: queue)[0]
        bench.go(to: "2026-12-03 00:59")
        #expect(bench.state(file) == .notStarted)
        bench.go(to: "2026-12-03 01:00")
        #expect(bench.manager.queue(queue)?.isRunning == true)
        await bench.receive("a.zip", 400)
        bench.go(to: "2026-12-03 05:59")
        #expect(bench.state(file) == .downloading)
        bench.go(to: "2026-12-03 06:00")
        #expect(bench.state(file) == .paused)
        #expect(bench.manager.queue(queue)?.isRunning == false)
        #expect(bench.manager.missedQueues.isEmpty)
    }

    @Test func aNewScheduleDoesNotStartForATimeAlreadyPassed() {
        let bench = Bench(now: "2026-12-02 02:00")
        let queue = night(bench)
        bench.add("a.zip", to: queue)
        bench.pass(1)
        #expect(bench.manager.queue(queue)?.isRunning == false)
        #expect(bench.manager.missedQueues.isEmpty)
        #expect(bench.manager.nextRun(of: queue) == Bench.date("2026-12-03 01:00", bench.calendar))
    }

    @Test func wakingInsideTheHoursStartsNow() {
        let bench = Bench()
        let queue = night(bench)
        bench.add("a.zip", to: queue)
        bench.go(to: "2026-12-03 04:00")
        #expect(bench.manager.queue(queue)?.isRunning == true)
    }

    @Test func wakingAfterTheHoursReportsItOnce() {
        let bench = Bench()
        let queue = night(bench)
        bench.add("a.zip", to: queue)
        bench.go(to: "2026-12-04 09:00")
        #expect(bench.manager.missedQueues == [queue])
        #expect(bench.manager.queue(queue)?.isRunning == false)
        bench.manager.dismissMissedQueue(queue)
        bench.pass(1)
        #expect(bench.manager.missedQueues.isEmpty)
        bench.go(to: "2026-12-05 01:00")
        #expect(bench.manager.queue(queue)?.isRunning == true)
    }

    @Test func aMissedQueueCanRunNow() {
        let bench = Bench()
        let queue = night(bench)
        let file = bench.add("a.zip", to: queue)[0]
        bench.go(to: "2026-12-03 09:00")
        bench.manager.runMissedQueue(queue)
        #expect(bench.manager.missedQueues.isEmpty)
        #expect(bench.state(file) == .connecting)
    }

    @Test func anEmptyQueueIsNeitherStartedNorMissed() {
        let bench = Bench()
        let queue = night(bench)
        bench.go(to: "2026-12-03 01:00")
        #expect(bench.manager.queue(queue)?.isRunning == false)
        bench.go(to: "2026-12-04 09:00")
        #expect(bench.manager.missedQueues.isEmpty)
    }

    @Test func startedByHandOutsideItsHoursRunsUntilTheNextStop() async {
        let bench = Bench()
        let queue = night(bench)
        let file = bench.add("a.zip", to: queue)[0]
        bench.manager.startQueue(queue)
        await bench.untilRunning("a.zip")
        bench.go(to: "2026-12-02 18:00")
        #expect(bench.state(file) == .downloading)
        bench.go(to: "2026-12-03 06:00")
        #expect(bench.state(file)?.isActive == false)
    }

    @Test func startedByHandAfterAStopThatNobodySawYet() {
        let bench = Bench()
        let queue = night(bench)
        bench.add("a.zip", to: queue)
        bench.clock.now = Bench.date("2026-12-03 10:00", bench.calendar)
        bench.manager.startQueue(queue)
        bench.pass(1)
        #expect(bench.manager.queue(queue)?.isRunning == true)
    }

    @Test func stoppedByHandInsideItsHoursStaysStopped() {
        let bench = Bench()
        let queue = night(bench)
        bench.add("a.zip", to: queue)
        bench.go(to: "2026-12-03 01:00")
        bench.manager.stopQueue(queue)
        bench.go(to: "2026-12-03 03:00")
        #expect(bench.manager.queue(queue)?.isRunning == false)
        #expect(bench.manager.missedQueues.isEmpty)
    }

    @Test func aRunMissedWhileTheAppWasClosed() async {
        let bench = Bench()
        let queue = night(bench)
        bench.add("a.zip", to: queue)
        await bench.relaunch(at: "2026-12-03 09:00")
        #expect(bench.manager.missedQueues == [queue])
        await bench.relaunch(at: "2026-12-03 10:00")
        #expect(bench.manager.missedQueues == [queue])
    }

    @Test func openingTheAppInsideTheHoursStartsTheQueue() async {
        let bench = Bench()
        let queue = night(bench)
        bench.add("a.zip", to: queue)
        await bench.relaunch(at: "2026-12-03 03:00")
        #expect(bench.manager.queue(queue)?.isRunning == true)
        await bench.untilRunning("a.zip")
    }

    @Test func aStopThatPassedWhileTheAppWasClosedCounts() async {
        let bench = Bench()
        let queue = night(bench)
        let file = bench.add("a.zip", to: queue)[0]
        bench.go(to: "2026-12-03 01:00")
        await bench.receive("a.zip", 300)
        await bench.relaunch(at: "2026-12-03 08:00")
        #expect(bench.manager.queue(queue)?.isRunning == false)
        #expect(bench.state(file) == .paused)
        #expect(bench.transfer.runs.count == 1)
    }

    @Test func theNextRunIsTheEarliestOfAllQueues() {
        let bench = Bench()
        let night = night(bench)
        let evening = self.night(bench) { $0.schedule = .init(startsAt: .init(20, 0)) }
        #expect(bench.manager.nextScheduledRun?.queue.id == evening)
        #expect(bench.manager.nextScheduledRun?.date == Bench.date("2026-12-02 20:00", bench.calendar))
        bench.go(to: "2026-12-02 21:00")
        #expect(bench.manager.nextScheduledRun?.queue.id == night)
        #expect(Bench().manager.nextScheduledRun == nil)
    }

    @Test func aScheduledRunTriesOnlyTemporaryFailuresAgain() async {
        let bench = Bench()
        let queue = night(bench) { $0.retries = 0 }
        let files = bench.add("gone.zip", "offline.zip", to: queue)
        bench.go(to: "2026-12-03 01:00")
        await bench.fail("gone.zip", .insecureConnection("bad"))
        await bench.fail("offline.zip", .timedOut)
        bench.go(to: "2026-12-04 01:00")
        #expect(bench.state(files[0]) == .failed(.insecureConnection("bad")))
        #expect(bench.state(files[1])?.isActive == true)
    }

    @Test func aQueueLeftRunningByAPauseStillRunsTheNextNight() async {
        let bench = Bench()
        let queue = night(bench, stops: false)
        let file = bench.add("a.zip", to: queue)[0]
        bench.go(to: "2026-12-03 01:00")
        await bench.untilRunning("a.zip")
        bench.manager.pauseAll()
        await bench.until("stopped", { bench.manager.runs.isEmpty })
        bench.go(to: "2026-12-04 01:00")
        #expect(bench.state(file)?.isActive == true)
    }

    // MARK: The main queue

    private func scheduleMain(_ bench: Bench, _ schedule: QueueSchedule) {
        var main = bench.manager.queues[0]
        main.schedule = schedule
        bench.manager.update(main)
    }

    @Test(arguments: [ClockTime(6, 0), nil]) func theMainQueueWaitsForItsStartTime(_ stop: ClockTime?) async {
        let bench = Bench()
        scheduleMain(bench, .init(startsAt: .init(1, 0), stopsAt: stop))
        let file = bench.add("a.zip", to: DownloadQueue.mainID)[0]
        bench.pass(1)
        #expect(bench.state(file) == .notStarted)
        bench.go(to: "2026-12-03 01:00")
        await bench.finish("a.zip")
        #expect(bench.state(file) == .finished)
        bench.go(to: "2026-12-03 12:00")
        #expect(bench.state(bench.add("b.zip", to: DownloadQueue.mainID)[0]) == .notStarted)
    }

    @Test func aFileThatRunsWhenTheMainQueueGetsAScheduleMayFinish() async {
        let bench = Bench()
        bench.add("a.zip", to: DownloadQueue.mainID)
        await bench.untilRunning("a.zip")
        scheduleMain(bench, .init(startsAt: .init(1, 0), stopsAt: .init(6, 0)))
        #expect(bench.manager.queues[0].isRunning)
        await bench.finish("a.zip")
        #expect(!bench.manager.queues[0].isRunning)
    }

    @Test func aNightWithoutFilesDoesNotOpenTheMainQueueForever() {
        let bench = Bench()
        scheduleMain(bench, .init(startsAt: .init(1, 0)))
        bench.go(to: "2026-12-03 01:00")
        bench.go(to: "2026-12-03 12:00")
        #expect(bench.state(bench.add("a.zip", to: DownloadQueue.mainID)[0]) == .notStarted)
    }

    @Test func theMainQueueStaysOpenDuringItsHours() async {
        let bench = Bench(now: "2026-12-02 02:00")
        scheduleMain(bench, .init(startsAt: .init(1, 0), stopsAt: .init(6, 0)))
        bench.add("a.zip", to: DownloadQueue.mainID)
        await bench.finish("a.zip")
        #expect(bench.manager.queues[0].isRunning)
    }

    @Test func withoutAStartTimeTheMainQueueRunsAgain() {
        let bench = Bench()
        scheduleMain(bench, .init(startsAt: .init(1, 0)))
        #expect(!bench.manager.queues[0].isRunning)
        scheduleMain(bench, .init())
        #expect(bench.manager.queues[0].isRunning)
        bench.manager.stopQueue(DownloadQueue.mainID)
        scheduleMain(bench, .init(stopsAt: .init(6, 0)))
        #expect(!bench.manager.queues[0].isRunning, "stopped by hand")
    }

    @Test func theClockFollowsTheTimeZoneOfTheMac() {
        let bench = Bench()
        let dependencies = DownloadManager.Dependencies(folder: bench.folder, downloadsFolder: bench.folder, transfer: bench.transfer,
                                                        media: bench.media, limiter: bench.limiter, credentials: bench.credentials, system: bench.system)
        #expect(dependencies.calendar == .autoupdatingCurrent)
    }

    // MARK: Awake

    @Test func theMacStaysAwakeWhileDownloading() async {
        let bench = Bench()
        #expect(!bench.system.isAwake)
        bench.add("a.zip")
        #expect(bench.system.isAwake)
        await bench.finish("a.zip")
        #expect(!bench.system.isAwake)
        bench.manager.settings.keepsMacAwake = false
        bench.add("b.zip")
        #expect(!bench.system.isAwake)
    }

    @Test func theMacStaysAwakeUntilTheQueueHasRun() async {
        let bench = Bench()
        bench.manager.settings.keepsMacAwake = false
        let queue = night(bench) { $0.keepsAwakeUntilRun = true }
        #expect(!bench.system.isAwake, "nothing to wait for yet")
        bench.add("a.zip", to: queue)
        #expect(bench.system.isAwake)
        bench.go(to: "2026-12-03 01:00")
        #expect(!bench.system.isAwake)
        await bench.finish("a.zip")
        #expect(!bench.system.isAwake)
    }
}
