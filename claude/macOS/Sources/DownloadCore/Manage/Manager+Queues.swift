import Foundation

/// What a running queue has done since it was started.
struct QueueRun {
    var startedAt: Date
    var rows: [QueueReport.Row] = []
}

extension DownloadManager {
    @discardableResult public func addQueue(named name: String) -> UUID {
        let queue = DownloadQueue(name: name.trimmingCharacters(in: .whitespaces))
        queues.append(queue)
        changed()
        return queue.id
    }

    /// Saves any change made in the scheduler window. Use `startQueue` and `stopQueue` to run it.
    public func update(_ queue: DownloadQueue) {
        guard let old = self.queue(queue.id) else { return }
        var new = queue
        new.isRunning = old.isRunning
        // A start time that has already passed today counts from the next time on.
        new.lastHandledWindow = queue.schedule == old.schedule ? old.lastHandledWindow : now
        if new.isMain, new.schedule != old.schedule {
            // With a start time, files wait for it. Without one, the main queue always runs.
            if new.schedule.startsAt == nil {
                new.isRunning = old.isRunning || old.schedule.startsAt != nil
            } else if !keepsRunning(new), !hasWork(new.id) {
                new.isRunning = false
            }
        }
        changeQueue(queue.id) { $0 = new }
        if new.isMain, new.isRunning, !old.isRunning { startQueue(new.id, retries: \.isTemporary) } else { changed() }
    }

    /// Its files stay in the list, without a queue. The main queue cannot be deleted.
    public func deleteQueue(_ id: UUID) {
        guard id != DownloadQueue.mainID, queue(id) != nil else { return }
        move(Set(items(inQueue: id).map(\.id)), toQueue: nil)
        queues.removeAll { $0.id == id }
        queueRuns[id] = nil
        missedQueues.removeAll { $0 == id }
        if settings.queueForLater == id { settings.queueForLater = nil }
        changed()
    }

    public func startQueue(_ id: UUID) {
        startQueue(id) { _ in true }
    }

    /// Puts everything unfinished in turn. Failed files are tried again when `retries` agrees; an expired URL needs the user first.
    func startQueue(_ id: UUID, retries: (DownloadFailure) -> Bool) {
        guard queue(id) != nil else { return }
        missedQueues.removeAll { $0 == id }
        changeQueue(id) { $0.isRunning = true }
        queueRuns[id] = QueueRun(startedAt: now)
        for item in items(inQueue: id) {
            switch item.state {
            case .notStarted, .paused: break
            case .failed(let failure) where retries(failure): break
            default: continue
            }
            forgetTries(item.id)
            change(item.id) { $0.state = .waiting }
        }
        changed()
        // With nothing to do it would never end, and files added later would not wait for its start time.
        if let queue = queue(id), !keepsRunning(queue), !hasWork(id) {
            changeQueue(id) { $0.isRunning = false }
            queueRuns[id] = nil
        }
    }

    public func stopQueue(_ id: UUID) {
        changeQueue(id) { $0.isRunning = false }
        queueRuns[id] = nil
        for item in items(inQueue: id) { halt(item.id, as: stoppedState) }
        changed()
    }

    /// A nil queue takes the files out of their queue.
    public func move(_ ids: Set<UUID>, toQueue id: UUID?) {
        let target = id.flatMap(queue)
        guard id == nil || target != nil else { return }
        let takesNow = target.map { takesFilesNow($0.id) } ?? false
        for item in items where ids.contains(item.id) && !item.state.isFinished && item.queueID != id {
            let position = nextPosition(in: id)
            change(item.id) {
                $0.queueID = id
                $0.queuePosition = position
            }
            if takesNow {
                if item.state == .notStarted || item.state == .paused { change(item.id) { $0.state = .waiting } }
            } else if item.isInTurn {
                halt(item.id, as: stoppedState)
            } else if target != nil, item.state.isActive {
                // Goes on, also after a failure, although its new queue does not run.
                startsNow.insert(item.id)
            }
        }
        changed()
    }

    public func reorder(queue id: UUID, itemIDs: [UUID]) {
        let files = items(inQueue: id).map(\.id)
        let order = itemIDs.filter(files.contains) + files.filter { !itemIDs.contains($0) }
        for (position, file) in order.enumerated() { change(file) { $0.queuePosition = position } }
        changed()
    }

    public func retryFailed(_ report: QueueReport) {
        let failed = Set(report.failed.map(\.id))
        for item in items where failed.contains(item.id) && !item.state.isFinished && !item.state.isActive {
            forgetTries(item.id)
            if let id = item.queueID, id != report.queueID, queue(id)?.isRunning != true { startsNow.insert(item.id) }
            change(item.id) { $0.state = .waiting }
        }
        // Runs the queue for these files only: the others are not in turn.
        if let queue = queue(report.queueID), !queue.isRunning {
            changeQueue(queue.id) { $0.isRunning = true }
            queueRuns[queue.id] = QueueRun(startedAt: now)
        }
        changed()
    }

    // MARK: The end of a queue

    /// Called when a download has finished or failed for good. Reports the queue when nothing is left to do in it.
    func record(_ row: QueueReport.Row, inQueue id: UUID?) {
        if let queue = id.flatMap(queue), queue.isRunning {
            var run = queueRuns[queue.id] ?? QueueRun(startedAt: now)
            run.rows.removeAll { $0.id == row.id }
            run.rows.append(row)
            queueRuns[queue.id] = run
            if !hasWork(queue.id) { finish(queue, run) }
        }
        startFinishAction()
    }

    private func finish(_ queue: DownloadQueue, _ run: QueueRun) {
        queueRuns[queue.id] = nil
        if !keepsRunning(queue) { changeQueue(queue.id) { $0.isRunning = false } }
        let report = QueueReport(queueID: queue.id, queueName: queue.name, rows: run.rows)
        heldReports.append(report)
        heldAction = heldAction.orStronger(queue.whenDone)
        emit(.queueFinished(report))
    }

    /// Without a start time the main queue always runs, so files added later start by themselves. With one, only until its stop time.
    private func keepsRunning(_ queue: DownloadQueue) -> Bool {
        guard queue.isMain, queue.schedule.startsAt != nil else { return queue.isMain }
        return queue.schedule.stopsAt != nil && queue.schedule.latestWindow(at: now, calendar: dependencies.calendar)?.contains(now) == true
    }

    /// Ends the run of a queue with a start time whose last file was paused or removed: new files wait for the next start.
    func takesFilesNow(_ id: UUID) -> Bool {
        guard let queue = queue(id), queue.isRunning else { return false }
        guard queue.schedule.startsAt != nil, !keepsRunning(queue), !hasWork(id) else { return true }
        changeQueue(id) { $0.isRunning = false }
        queueRuns[id] = nil
        return false
    }

    /// Something in it runs or is in turn.
    func hasWork(_ id: UUID) -> Bool { items.contains { $0.queueID == id && ($0.state.isActive || $0.isInTurn) } }

    private func stoppedState(_ item: DownloadItem) -> DownloadState { item.receivedBytes > 0 ? .paused : .notStarted }
}

extension DownloadItem {
    /// Would run when its queue starts.
    var waitsForQueue: Bool {
        switch state {
        case .notStarted, .waiting, .paused, .retrying: true
        case .failed(let failure): failure.isTemporary
        default: false
        }
    }
}
