import Foundation

extension DownloadManager {
    public func resume(_ ids: Set<UUID>) {
        for item in items where ids.contains(item.id) && !item.state.isFinished && !item.state.isActive {
            forgetTries(item.id)
            if item.queueID != nil { startsNow.insert(item.id) }
            change(item.id) { $0.state = .waiting }
        }
        changed()
    }

    public func pause(_ ids: Set<UUID>) {
        for id in ids { halt(id) { _ in .paused } }
        changed()
    }

    public func pauseAll() { pause(Set(items.map(\.id))) }

    /// Bytes that pausing these downloads would throw away, because their servers cannot resume.
    public func bytesLostByPausing(_ ids: Set<UUID>) -> Int64 {
        items.reduce(0) { $0 + (ids.contains($1.id) && $1.state.isActive && losesDataWhenStopped($1) ? $1.receivedBytes : 0) }
    }

    /// Deletes what was fetched and begins again, with a new URL when one is given.
    public func restart(_ id: UUID, with newURL: URL? = nil) {
        guard let item = item(id) else { return }
        stopRun(id, .deletingData)
        if missingDisk(of: item) != nil { change(id) { $0.partsFolder = nil } }
        forgetTries(id)
        if let newURL { setURL(newURL, of: id) }
        change(id) {
            $0.checkpoint = nil
            $0.receivedBytes = 0
            $0.totalBytes = nil
            $0.canResume = $0.media == nil ? nil : true
            $0.activeSeconds = 0
            $0.dateFinished = nil
            $0.media?.videoPiecesDone = 0
            $0.media?.audioPiecesDone = 0
            $0.state = .waiting
            if $0.queueID != nil { startsNow.insert(id) }
        }
        changed()
    }

    /// Unfinished data is always deleted. The finished file is moved to the Trash only when asked.
    public func remove(_ ids: Set<UUID>, movesFilesToTrash: Bool) {
        for item in items where ids.contains(item.id) {
            if item.state.isFinished {
                // Another entry may have a newer file in the same place.
                let isShared = items.contains { !ids.contains($0.id) && $0.state.isFinished && $0.fileURL.path == item.fileURL.path }
                if movesFilesToTrash, !isShared { try? dependencies.system.moveToTrash(item.fileURL) }
            } else {
                stopRun(item.id, .deletingData)
            }
            forgetTries(item.id)
            progress[item.id] = nil
            typedLogins[item.id] = nil
            replacements[item.id] = nil
            newPartsFolders[item.id] = nil
            guessedNames.remove(item.id)
        }
        items.removeAll { ids.contains($0.id) }
        changed()
    }

    /// Takes finished downloads off the list. Files stay on the Mac.
    public func clearFinished() { remove(Set(items.filter(\.state.isFinished).map(\.id)), movesFilesToTrash: false) }

    public func refreshURL(_ id: UUID, with newURL: URL, context: RequestContext? = nil) async -> RefreshOutcome {
        guard let item = item(id), !item.state.isFinished else { return .failed(.notFound) }
        guard item.media == nil else { return .failed(.unsupportedMedia("a stream can't go on from a new URL")) }
        let (url, login) = newURL.separatingLogin
        if let login { remember(login, for: id, at: url, saves: false) }
        let context = context ?? item.context.moved(from: item.url, to: url)
        do {
            let result = try await dependencies.transfer.probe(request(id, url: url, context: context))
            return await use(result, of: url, context: context, for: id)
        } catch {
            return .failed(HTTPSupport.failure(error))
        }
    }

    /// Goes on from the new URL when it gives the file that was started.
    func use(_ result: ProbeResult, of url: URL, context: RequestContext, for id: UUID) async -> RefreshOutcome {
        guard let item = item(id), !item.state.isFinished else { return .failed(.notFound) }
        guard isSameFile(result, item) else { return .differentFile(newSize: result.totalBytes) }
        guard item.receivedBytes == 0 || result.acceptsRanges else { return .failed(.unexpectedReply("this server can't resume the file")) }
        halt(id) { _ in .paused }
        // Its last checkpoint still names the old URL.
        await runs[id]?.ended?.value
        setURL(url, of: id)
        change(id) {
            $0.context = context
            $0.totalBytes = result.totalBytes ?? $0.totalBytes
            $0.canResume = result.acceptsRanges
            $0.checkpoint?.finalURL = result.finalURL
            $0.checkpoint?.validator = result.validator
        }
        resume([id])
        return .continued
    }

    private func isSameFile(_ new: ProbeResult, _ item: DownloadItem) -> Bool {
        let old = item.checkpoint?.validator
        let sameETag = old?.hasStrongETag == true && old?.etag == new.validator.etag
        guard let oldSize = item.totalBytes, let newSize = new.totalBytes else { return item.receivedBytes == 0 || sameETag }
        guard oldSize == newSize else { return false }
        // Another server may name the same file differently, so its labels say nothing.
        guard let old, let oldHost = item.checkpoint?.finalURL.host, oldHost == new.finalURL.host else { return true }
        // Weak ETags that differ show a change. The same one proves nothing.
        if let oldTag = old.etag, let newTag = new.validator.etag, oldTag.trimmingPrefix("W/") != newTag.trimmingPrefix("W/") { return false }
        if sameETag { return true }
        guard let oldDate = old.lastModified, let newDate = new.validator.lastModified else { return true }
        return oldDate == newDate
    }

    /// Answers `.loginNeeded` and tries again.
    public func provideLogin(_ credential: Credential, for id: UUID, saves: Bool) {
        guard let url = item(id)?.url else { return }
        remember(credential, for: id, at: url, saves: saves)
        resume([id])
    }

    public func setSpeedLimit(_ bytesPerSecond: Int64?, keepsAfterPause: Bool, for id: UUID) {
        change(id) {
            $0.speedLimit = bytesPerSecond
            $0.keepsSpeedLimit = keepsAfterPause
        }
        changed()
    }

    /// Takes effect at once when the server can resume, else at the next start.
    public func setConnections(_ count: Int?, for id: UUID) {
        guard let item = item(id), item.connections != count else { return }
        change(id) { $0.connections = count }
        if item.state.isActive, item.canResume == true, item.media == nil, let run = runs[id], !run.isMovingFile {
            stopRun(id, .keepingData)
            continuing.insert(id)
            if item.queueID != nil { startsNow.insert(id) }
            change(id) { $0.state = .waiting }
        }
        changed()
    }

    public func setCompletion(_ options: CompletionOptions, for id: UUID) {
        change(id) { $0.completion = options }
        scheduleSave()
    }

    /// Changes the note, and the URL of a download that is not running (Get Info).
    public func edit(_ id: UUID, url: URL, note: String) {
        guard let item = item(id) else { return }
        change(id) { $0.note = note }
        if item.url != url, !item.state.isActive {
            setURL(url, of: id)
            change(id) {
                $0.checkpoint?.finalURL = $0.url
                if $0.state == .urlExpired { $0.state = .paused }
            }
        }
        changed()
    }

    /// Used when the disk is full. Unfinished data on a full startup disk moves to the disk of `folder` at the next try.
    public func changeFolder(_ id: UUID, to folder: URL) throws {
        guard let item = item(id), !item.state.isFinished else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        newPartsFolders[id] = newPartsFolder(for: item, in: folder)
        change(id) { $0.folder = folder }
        scheduleSave()
    }

    // MARK: Helpers

    /// Stops a download that runs or waits. Data that its server cannot continue is deleted.
    func halt(_ id: UUID, as state: (DownloadItem) -> DownloadState) {
        guard let item = item(id), item.state.isActive || item.isInTurn, runs[id]?.isMovingFile != true else { return }
        let losesData = losesDataWhenStopped(item)
        stopRun(id, losesData ? .deletingData : .keepingData)
        forgetTries(id)
        progress[id] = nil
        change(id) {
            if losesData {
                $0.checkpoint = nil
                $0.receivedBytes = 0
            }
            if !$0.keepsSpeedLimit { $0.speedLimit = nil }
            $0.state = state($0)
        }
    }

    private func losesDataWhenStopped(_ item: DownloadItem) -> Bool {
        item.canResume == false && item.media == nil && item.checkpoint?.isComplete != true
    }

    private func setURL(_ newURL: URL, of id: UUID) {
        let (url, login) = newURL.separatingLogin
        if let login { remember(login, for: id, at: url, saves: false) }
        change(id) {
            $0.context = $0.context.moved(from: $0.url, to: url)
            $0.url = url
        }
    }
}

extension RequestContext {
    /// Cookies stay with the site they came from.
    public func moved(from old: URL, to new: URL) -> RequestContext {
        guard !HTTPSupport.isSameSite(old, new) else { return self }
        var context = self
        context.cookies = nil
        return context
    }
}

extension DownloadItem {
    /// Waiting for its turn or for the next try.
    var isInTurn: Bool {
        switch state {
        case .waiting, .retrying: true
        default: false
        }
    }
}
