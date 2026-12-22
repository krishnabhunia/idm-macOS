import Foundation

extension DownloadManager {
    /// Runs the scheduler, retries, speed-limit hours and countdowns. The app calls it once a second; tests call it by hand.
    public func tick() {
        guard !isShuttingDown else { return }
        stopScheduledQueues()
        startScheduledQueues()
        for item in items {
            if case .retrying(_, _, let next, _) = item.state, next <= now { change(item.id) { $0.state = .waiting } }
        }
        lastTick = now
        startWaiting()
        applyLimits()
        updateKeepsAwake()
        countDown()
    }

    /// The next scheduled start over all queues.
    public var nextScheduledRun: (queue: DownloadQueue, date: Date)? {
        queues.compactMap { queue in nextRun(of: queue.id).map { (queue: queue, date: $0) } }.min { $0.date < $1.date }
    }

    public func nextRun(of id: UUID) -> Date? { queue(id)?.schedule.nextStart(after: now, calendar: dependencies.calendar) }

    public func runMissedQueue(_ id: UUID) { startQueue(id) }

    public func dismissMissedQueue(_ id: UUID) {
        missedQueues.removeAll { $0 == id }
        scheduleSave()
    }

    // MARK: Queues

    private func stopScheduledQueues() {
        for queue in queues where queue.isRunning {
            // A queue started by hand after the stop time runs on until the next one.
            let since = max(lastTick, queueRuns[queue.id]?.startedAt ?? .distantPast)
            if queue.schedule.stops(after: since, upTo: now, calendar: dependencies.calendar) { stopQueue(queue.id) }
        }
    }

    private func startScheduledQueues() {
        for queue in queues {
            guard let window = queue.schedule.latestWindow(at: now, calendar: dependencies.calendar),
                  window.start > queue.lastHandledWindow ?? .distantPast else { continue }
            changeQueue(queue.id) { $0.lastHandledWindow = window.start }
            scheduleSave()
            // After "Pause" a queue may still count as running, with nothing to do.
            guard !queue.isRunning || !hasWork(queue.id) else { continue }
            let hasFiles = items(inQueue: queue.id).contains(where: \.waitsForQueue)
            if window.contains(now) {
                // Without files there is nothing to run. Only the main queue also runs for files that come later.
                if hasFiles || queue.isMain { startQueue(queue.id, retries: \.isTemporary) }
            } else if hasFiles, !missedQueues.contains(queue.id) {
                missedQueues.append(queue.id)
            }
        }
    }

    // MARK: Sleep

    func updateKeepsAwake() {
        let isDownloading = items.contains { $0.state.isActive || $0.isInTurn } || pending.contains { runs[$0.id] != nil }
        let awake = !isShuttingDown && ((settings.keepsMacAwake && isDownloading) || queues.contains(where: waitsForRun))
        guard awake != keepsAwake else { return }
        keepsAwake = awake
        dependencies.system.setKeepsAwake(awake)
    }

    /// Has files, a scheduled start ahead, and the wish to be awake for it.
    private func waitsForRun(_ queue: DownloadQueue) -> Bool {
        queue.keepsAwakeUntilRun && !queue.isRunning && nextRun(of: queue.id) != nil &&
            items(inQueue: queue.id).contains(where: \.waitsForQueue)
    }

    // MARK: When everything has finished

    public func performFinishActionNow() {
        guard let action = countdown?.action else { return }
        countdown = nil
        // Asked for these downloads, not for those of another day.
        settings.whenAllFinish = .nothing
        // When macOS refuses, the Mac simply stays on.
        switch action {
        case .nothing: break
        case .quit: dependencies.system.quit()
        case .sleep: try? dependencies.system.sleepNow()
        case .shutDown: try? dependencies.system.shutDown()
        }
    }

    public func cancelFinishAction() { countdown = nil }

    /// Something still runs or waits, also for an answer, or the Mac must stay on for a scheduled queue that has not run yet.
    var isBusy: Bool { !pending.isEmpty || hasMoreToDo }

    private var hasMoreToDo: Bool {
        let hasRun = Set((heldReports + (countdown?.reports ?? [])).map(\.queueID))
        return items.contains { $0.state.isActive || $0.isInTurn } ||
            queues.contains { waitsForRun($0) && !hasRun.contains($0.id) }
    }

    /// Called when a download has ended by itself, so pausing or removing the last one never puts the Mac to sleep.
    func startFinishAction() {
        finishWaitsForAnswer = !pending.isEmpty && !hasMoreToDo
        guard !isBusy else { return }
        let action = settings.whenAllFinish.orStronger(heldAction)
        if action != .nothing { countdown = FinishCountdown(action: action, secondsLeft: 60, reports: heldReports) }
        forgetHeldActions()
    }

    func forgetHeldActions() {
        heldReports = []
        heldAction = .nothing
    }

    /// Counts ticks, not the clock: after a sleep in between, the user still gets the seconds that were left.
    private func countDown() {
        guard let secondsLeft = countdown?.secondsLeft else { return }
        guard !isBusy else { return countdown = nil }
        if secondsLeft > 1 { countdown?.secondsLeft = secondsLeft - 1 } else { performFinishActionNow() }
    }
}

extension FinishAction {
    /// When two actions are asked for, the more far-reaching one wins.
    func orStronger(_ other: FinishAction) -> FinishAction {
        [.shutDown, .sleep, .quit].first { $0 == self || $0 == other } ?? .nothing
    }
}
