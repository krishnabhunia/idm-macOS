import Foundation

/// A transfer that has not ended yet.
@MainActor
final class Run {
    enum Stop { case keepingData, deletingData }

    let cancel: @Sendable () -> Void
    /// Set once the transfer was told to stop. From then on only its last checkpoint counts.
    var stop: Stop?
    var isConnected = false
    /// The file is complete and on its way to its folder: too late to pause.
    var isMovingFile = false
    var bytesAtStart: Int64 = 0
    var lastEvent: Date
    var ended: Task<Void, Never>?

    init(startedAt: Date, cancel: @escaping @Sendable () -> Void) {
        self.lastEvent = startedAt
        self.cancel = cancel
    }
}

enum RunEvent: Sendable { case file(TransferEvent), media(MediaEvent) }

/// A complete file, still in the folder for unfinished data.
struct FetchedFile: Sendable {
    var url: URL
    var checkpoint: TransferCheckpoint?
}

/// Goes only to the server it was typed for.
struct TypedLogin {
    var credential: Credential
    var url: URL
    var saves: Bool
}

extension DownloadManager {
    // MARK: Whose turn it is

    /// Starts waiting downloads until every limit is reached.
    func startWaiting() {
        guard !isShuttingDown, !isLoading else { return }
        for item in items where startsNow.contains(item.id) { beginIfWaiting(item.id) }
        for queue in queues where queue.isRunning {
            let files = items(inQueue: queue.id)
            begin(files.filter { $0.state == .waiting }, places: queue.simultaneous - files.count { $0.state.isActive })
        }
        let others = items.filter { $0.queueID == nil }
        begin(others.filter { $0.state == .waiting }, places: settings.simultaneousOutsideQueues - others.count { $0.state.isActive })
    }

    private func begin(_ waiting: [DownloadItem], places: Int) {
        for item in waiting.prefix(max(0, places)) { beginIfWaiting(item.id) }
    }

    /// When the last transfer has not ended yet, the download keeps its place and is asked again then.
    private func beginIfWaiting(_ id: UUID) {
        guard let item = item(id), item.state == .waiting, runs[id]?.stop == nil else { return }
        countdown = nil
        let run = runs[id]
        change(id) {
            $0.state = run?.isConnected == true ? .downloading : .connecting
            $0.lastTry = now
            if typedLogins[id]?.url.isSameSite(as: $0.url) != true { $0.loginID = logins.best(for: $0.url)?.id }
        }
        // A download that was already being fetched while the user decided just goes on.
        if run == nil { startRun(id) }
        if failedTries[id] == nil, continuing.remove(id) == nil { emit(.started(id)) }
    }

    // MARK: Starting and stopping transfers

    private func startRun(_ id: UUID) {
        guard var item = item(id) else { return }
        if let media = item.media { return startMedia(item, media) }
        let hasPart = FileManager.default.fileExists(atPath: partFile(id).path)
        if !hasPart || (item.canResume == false && item.checkpoint?.isComplete != true) {
            item.checkpoint = nil
            item.receivedBytes = 0
            change(id) { $0 = item }
        }
        startTransfer(id, url: item.url, context: item.context, connections: item.connections, checkpoint: item.checkpoint)
    }

    func startTransfer(_ id: UUID, url: URL, context: RequestContext, connections: Int? = nil, checkpoint: TransferCheckpoint? = nil) {
        let file = partFile(id)
        if let checkpoint, checkpoint.isComplete {
            return launch(id) { _ in FetchedFile(url: file, checkpoint: checkpoint) }
        }
        var request = request(id, url: url, context: context)
        request.connections = connections ?? self.connections(for: url)
        request.checkpoint = checkpoint
        launch(id) { [request, transfer = dependencies.transfer] report in
            let checkpoint = try await transfer.run(request) { report(.file($0)) }
            return FetchedFile(url: file, checkpoint: checkpoint)
        }
    }

    private func startMedia(_ item: DownloadItem, _ plan: MediaPlan) {
        let login = credential(for: item.url, id: item.id)
        let request = MediaRequest(id: item.id, plan: plan, workFolder: workFolder(item.id), output: mediaOutput(item.id),
                                   context: item.context, credential: login, proxy: settings.proxy, proxyPassword: proxyPassword)
        launch(item.id) { [media = dependencies.media] report in
            try FileManager.default.createDirectory(at: request.workFolder, withIntermediateDirectories: true)
            return FetchedFile(url: try await media.run(request) { report(.media($0)) })
        }
    }

    /// Runs the work away from the main actor and brings its events back in order.
    private func launch(_ id: UUID, _ work: @escaping @Sendable (@escaping @Sendable (RunEvent) -> Void) async throws -> FetchedFile) {
        try? FileManager.default.createDirectory(at: partsFolder, withIntermediateDirectories: true)
        applyLimits(including: id)
        let (events, continuation) = AsyncStream.makeStream(of: RunEvent.self)
        let task = Task.detached { [limitsTask] in
            defer { continuation.finish() }
            await limitsTask?.value
            try Task.checkCancellation()
            return try await work { continuation.yield($0) }
        }
        let run = Run(startedAt: now) { task.cancel() }
        run.bytesAtStart = item(id)?.receivedBytes ?? 0
        runs[id] = run
        run.ended = Task { [weak self] in
            for await event in events { self?.handle(event, of: id, run) }
            await self?.ended(id, run, await task.result)
        }
    }

    /// Stops the transfer, if there is one, and deletes its data when asked.
    func stopRun(_ id: UUID, _ how: Run.Stop) {
        guard let run = runs[id] else {
            if how == .deletingData { deleteParts(id) }
            return
        }
        if run.stop != .deletingData { run.stop = how }
        run.cancel()
    }

    // MARK: Events of a transfer

    private func handle(_ event: RunEvent, of id: UUID, _ run: Run) {
        if run.stop != nil {
            if run.stop == .keepingData, case .file(.checkpoint(let checkpoint)) = event { keep(checkpoint, for: id) }
            return
        }
        guard item(id) != nil else { return handleWhileAsking(event, of: id, run) }
        // A long gap means that the Mac was asleep.
        let seconds = min(60, max(0, now.timeIntervalSince(run.lastEvent)))
        run.lastEvent = now
        change(id) { $0.activeSeconds += seconds }
        switch event {
        case .file(.connected(let result)): connected(id, run, result)
        case .file(.progress(let new)):
            progress[id] = new
            change(id) {
                $0.receivedBytes = new.received
                $0.totalBytes = new.total ?? $0.totalBytes
            }
        case .file(.checkpoint(let checkpoint)): keep(checkpoint, for: id)
        case .media(.progress(let plan, let received, let total, let speed)):
            loginAccepted(id)
            progress[id] = TransferProgress(received: received, total: total, bytesPerSecond: speed)
            change(id) {
                $0.media = plan
                $0.receivedBytes = received
                $0.totalBytes = total ?? $0.totalBytes
                $0.sizeIsEstimate = true
                $0.state = .downloading
            }
            scheduleSave()
        case .media(.joining):
            progress[id] = nil
            change(id) { $0.state = .joining }
        }
    }

    private func handleWhileAsking(_ event: RunEvent, of id: UUID, _ run: Run) {
        guard case .file(let event) = event else { return }
        switch event {
        case .connected: run.isConnected = true
        case .progress(let new): changePending(id) { $0.fetchedBytes = new.received }
        case .checkpoint(let checkpoint): keep(checkpoint, for: id)
        }
    }

    private func keep(_ checkpoint: TransferCheckpoint, for id: UUID) {
        if item(id) != nil {
            change(id) {
                $0.checkpoint = checkpoint
                if runs[id]?.stop != nil { $0.receivedBytes = checkpoint.receivedBytes }
            }
            scheduleSave()
        } else if pending.contains(where: { $0.id == id }) {
            pendingCheckpoints[id] = checkpoint
        }
    }

    private func connected(_ id: UUID, _ run: Run, _ result: ProbeResult) {
        run.isConnected = true
        loginAccepted(id)
        change(id) {
            $0.state = .downloading
            $0.totalBytes = result.totalBytes ?? $0.totalBytes
            $0.canResume = result.acceptsRanges
        }
        if guessedNames.remove(id) != nil, let name = result.suggestedName { rename(id, to: FileNames.sanitise(name)) }
        if let failure = missingSpace(for: id) {
            stopRun(id, .keepingData)
            failed(id, failure)
        }
        scheduleSave()
    }

    /// The server knows the name better than the URL. A different type may also mean another category.
    private func rename(_ id: UUID, to name: String) {
        guard let item = item(id), item.fileName != name else { return }
        let usesCategoryFolder = item.folder == folder(for: item.categoryID)
        change(id) {
            $0.fileName = name
            guard usesCategoryFolder, LocalNames.fileType(name) != LocalNames.fileType(item.fileName) else { return }
            $0.categoryID = categoryID(for: name)
            $0.folder = folder(for: $0.categoryID)
        }
    }

    private func missingSpace(for id: UUID) -> DownloadFailure? {
        guard let item = item(id), let total = item.totalBytes else { return nil }
        func missing(_ needed: Int64, at folder: URL) -> DownloadFailure? {
            guard let free = dependencies.system.freeSpace(at: folder), free < needed else { return nil }
            return .diskFull(needed: needed, available: free)
        }
        if let failure = missing(total - item.receivedBytes, at: partsFolder) { return failure }
        // The folder itself may not exist yet.
        var folder = item.folder
        while folder.pathComponents.count > 1, FileMover.volume(of: folder) == nil { folder.deleteLastPathComponent() }
        return FileMover.volume(of: folder) == FileMover.volume(of: partsFolder) ? nil : missing(total, at: folder)
    }

    // MARK: The end of a transfer

    private func ended(_ id: UUID, _ run: Run, _ result: Result<FetchedFile, any Error>) async {
        var failure: DownloadFailure?
        var target: URL?
        switch result {
        case .success(let file):
            if let checkpoint = file.checkpoint, run.stop != .deletingData { keep(checkpoint, for: id) }
            guard run.stop == nil, item(id) != nil else { break }
            run.isMovingFile = true
            do { target = try await deliver(file, for: id) } catch { failure = moveFailure(error, for: id) }
        case .failure(let error):
            if run.stop == nil { failure = error is CancellationError ? .other("the transfer was stopped") : HTTPSupport.failure(error) }
        }

        runs[id] = nil
        progress[id] = nil
        if run.stop == .deletingData {
            // Removed or restarted meanwhile, perhaps while the file was being moved.
            if let target { try? FileManager.default.removeItem(at: target) }
            deleteParts(id)
        } else if let target {
            finished(id, target)
        } else if let failure {
            if item(id) != nil { transferFailed(id, run, failure) } else { changePending(id) { $0.problem = failure } }
        }
        if !isShuttingDown { changed() }
    }

    private func deliver(_ file: FetchedFile, for id: UUID) async throws -> URL {
        guard let item = item(id) else { throw CancellationError() }
        var name = item.fileName
        if let media = item.media {
            // The joiner may have made another type than planned.
            if LocalNames.fileType(name) == media.container { name = (name as NSString).deletingPathExtension }
            name += "." + file.url.pathExtension
        }
        // The mark goes along with the file, so it is never in the folder without one.
        dependencies.system.markAsDownloaded(file.url, from: item.url, page: item.context.sourcePage)
        return try await mover.move(file.url, to: item.folder, named: name) { [weak self] in
            // To the Trash, not deleted. If that fails, the new file gets a free name instead.
            if let old = self?.replacements[id] { self?.remove([old], movesFilesToTrash: true) }
        }
    }

    private func moveFailure(_ error: any Error, for id: UUID) -> DownloadFailure {
        guard (error as? CocoaError)?.code == .fileWriteOutOfSpace, let item = item(id) else { return .cannotWrite(error.localizedDescription) }
        return .diskFull(needed: item.receivedBytes, available: dependencies.system.freeSpace(at: item.folder) ?? 0)
    }

    private func finished(_ id: UUID, _ file: URL) {
        guard let item = item(id) else { return }
        dependencies.system.markAsDownloaded(file, from: item.url, page: item.context.sourcePage)
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? item.receivedBytes
        change(id) {
            $0.fileName = file.lastPathComponent
            $0.state = .finished
            $0.dateFinished = now
            $0.totalBytes = size
            $0.receivedBytes = size
            $0.sizeIsEstimate = false
            $0.checkpoint = nil
            $0.context.cookies = nil
            $0.queueID = nil
        }
        deleteParts(id)
        let tries = (failedTries[id] ?? 0) + 1
        forgetTries(id)
        replacements[id] = nil
        typedLogins[id] = nil
        guessedNames.remove(id)
        emit(.finished(id))
        if item.completion.openFile { dependencies.system.open(file) }
        record(QueueReport.Row(id: id, fileName: file.lastPathComponent, failure: nil, tries: tries), inQueue: item.queueID)
    }

    private func transferFailed(_ id: UUID, _ run: Run, _ failure: DownloadFailure) {
        guard let item = item(id) else { return }
        // Only what the last checkpoint counts is sure to be on disk.
        if item.media == nil { change(id) { $0.receivedBytes = $0.checkpoint?.receivedBytes ?? 0 } }
        // A connection that drops now and then must not use up the tries of a large file that does get further.
        if item.canResume == true, item.receivedBytes > run.bytesAtStart { failedTries[id] = nil }
        failed(id, failure)
    }

    private func failed(_ id: UUID, _ failure: DownloadFailure) {
        guard let item = item(id) else { return }
        let tries = (failedTries[id] ?? 0) + 1
        failedTries[id] = tries
        let retries = queue(item.queueID ?? UUID())?.retries ?? 10
        if failure.isTemporary, tries <= retries {
            change(id) {
                $0.state = .retrying(attempt: tries, of: retries, next: now.addingTimeInterval(Double(settings.secondsBeforeRetry)), reason: failure)
            }
            return
        }
        forgetTries(id)
        switch failure {
        case .fileChanged(let newSize):
            change(id) { $0.state = .paused }
            emit(.cannotResume(id, newSize: newSize))
        case .forbidden where hasExpired(item), .notFound where hasExpired(item):
            change(id) { $0.state = .urlExpired }
            emit(.urlExpired(id))
        default:
            change(id) { $0.state = .failed(failure) }
            if case .loginRefused = failure { emit(.loginNeeded(id)) } else { emit(.failed(id)) }
        }
        record(QueueReport.Row(id: id, fileName: item.fileName, failure: failure, tries: tries), inQueue: item.queueID)
    }

    /// The URL worked before. A stream is different: it cannot go on from a new URL, so it simply fails.
    private func hasExpired(_ item: DownloadItem) -> Bool {
        let cameFromBrowser = item.context.userAgent != nil || item.context.sourcePage != nil
        return item.media == nil && (item.receivedBytes > 0 || cameFromBrowser)
    }

    func forgetTries(_ id: UUID) {
        failedTries[id] = nil
        startsNow.remove(id)
        continuing.remove(id)
    }

    func remember(_ login: Credential, for id: UUID, at url: URL, saves: Bool) {
        typedLogins[id] = TypedLogin(credential: login, url: url, saves: saves)
    }

    // MARK: What a request needs

    func request(_ id: UUID, url: URL, context: RequestContext) -> TransferRequest {
        TransferRequest(id: id, url: url, partFile: partFile(id), context: context, credential: credential(for: url, id: id),
                        proxy: settings.proxy, proxyPassword: proxyPassword)
    }

    private func connections(for url: URL) -> Int { settings.serverRules.best(for: url)?.connections ?? settings.connections }

    private var proxyPassword: String? {
        guard settings.proxy.mode == .custom, !settings.proxy.userName.isEmpty else { return nil }
        return try? dependencies.credentials.password(for: ProxySettings.passwordID)
    }

    /// What the user typed for this download, else the most specific saved login.
    private func credential(for url: URL, id: UUID) -> Credential? {
        if let typed = typedLogins[id], typed.url.isSameSite(as: url) { return typed.credential }
        guard let login = logins.best(for: url), let password = try? dependencies.credentials.password(for: login.id) else { return nil }
        return Credential(userName: login.userName, password: password)
    }

    /// Saves a typed login for its server once the server has let it in.
    func loginAccepted(_ id: UUID) {
        guard let typed = typedLogins[id], typed.saves, let pattern = SitePattern(site: typed.url)?.text else { return }
        typedLogins[id]?.saves = false
        var login = logins.first { $0.pattern == pattern } ?? SiteLogin(pattern: pattern, userName: "")
        login.userName = typed.credential.userName
        guard (try? save(login, password: typed.credential.password)) != nil else { return }
        change(id) { $0.loginID = login.id }
    }

    // MARK: Files of unfinished downloads

    var partsFolder: URL { dependencies.folder.appendingPathComponent("Parts", isDirectory: true) }
    func partFile(_ id: UUID) -> URL { partsFolder.appendingPathComponent("\(id).part") }
    private func workFolder(_ id: UUID) -> URL { partsFolder.appendingPathComponent("\(id)", isDirectory: true) }
    private func mediaOutput(_ id: UUID) -> URL { partsFolder.appendingPathComponent("\(id)-joined") }

    func deleteParts(_ id: UUID) { deleteParts { $0.hasPrefix(id.uuidString) } }

    func deleteParts(where isUnwanted: (String) -> Bool) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: partsFolder.path)) ?? []
        for name in names where isUnwanted(name) {
            try? FileManager.default.removeItem(at: partsFolder.appendingPathComponent(name))
        }
    }
}
