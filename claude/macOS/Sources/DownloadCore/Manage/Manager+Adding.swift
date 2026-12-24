import Foundation

extension DownloadManager {
    /// Checks the URL and calls `onEvent(.askAbout)`, or adds it straight away when settings say not to ask.
    /// Returns when the server has answered. `.askAbout` is sent before that.
    @discardableResult
    public func propose(_ url: URL, origin: PendingDownload.Origin = .typed, context: RequestContext = .init(),
                        suggestedName: String? = nil, login: Credential? = nil, savesLogin: Bool = false) async -> PendingDownload {
        let (url, loginInURL) = url.separatingLogin
        let login = login ?? loginInURL
        if let open = pending.first(where: { $0.url == url && $0.media == nil }) {
            emit(.askAbout(open))
            if let login { await retryCheck(open.id, login: login, savesLogin: savesLogin) }
            return pending.first { $0.id == open.id } ?? open
        }
        let new = newPending(url, origin: origin, context: context, name: suggestedName)
        if let login { remember(login, for: new.id, at: url, saves: savesLogin) }
        return await ask(about: new)
    }

    /// Tries again after the user typed a login into "Add URL" or the login window.
    public func retryCheck(_ pendingID: UUID, login: Credential?, savesLogin: Bool) async {
        if let login, let url = pending.first(where: { $0.id == pendingID })?.url {
            remember(login, for: pendingID, at: url, saves: savesLogin)
        }
        await check(pendingID)
    }

    /// The user pressed "Start download" or "Download later". Returns the new download, or nil when it was dropped.
    /// `remembersFolder` makes `pending.folder` the folder of its category.
    @discardableResult
    public func confirm(_ pending: PendingDownload, start: StartChoice, remembersFolder: Bool = false) async -> UUID? {
        guard let index = self.pending.firstIndex(where: { $0.id == pending.id }) else { return nil }
        let known = self.pending.remove(at: index)
        if remembersFolder, let category = categories.firstIndex(where: { $0.id == pending.categoryID }) {
            categories[category].folder = pending.folder
        }
        if case .later(let queue) = start { settings.queueForLater = queue }
        var pending = pending
        pending.url = pending.url.separatingLogin.url
        if pending.url == known.url {
            // The window may still hold what was known when it opened.
            pending.totalBytes = known.totalBytes
            pending.canResume = known.canResume
            pending.fetchedBytes = known.fetchedBytes
            if pending.fileName != known.fileName { guessedNames.remove(pending.id) }
        } else {
            stopRun(pending.id, .deletingData)
            pendingCheckpoints[pending.id] = nil
            pending.totalBytes = nil
            pending.canResume = nil
            pending.fetchedBytes = 0
        }
        add(pending, start: start)
        return pending.id
    }

    /// The user cancelled. Deletes what was already fetched.
    public func discard(_ pendingID: UUID) {
        guard pending.contains(where: { $0.id == pendingID }) else { return }
        pending.removeAll { $0.id == pendingID }
        forgetPending(pendingID)
        changed()
    }

    /// Applies a choice from "Already in your list". Returns the changed pending download, or nil when nothing more is needed.
    public func resolveDuplicate(_ pendingID: UUID, choice: DuplicateChoice, always: Bool) -> PendingDownload? {
        if always { settings.duplicateChoice = choice }
        guard let index = pending.firstIndex(where: { $0.id == pendingID }) else { return nil }
        guard let resolved = apply(choice, to: pending[index]) else {
            discard(pendingID)
            return nil
        }
        guard settings.showsFileInfo else {
            pending.remove(at: index)
            add(resolved, start: .now)
            return nil
        }
        pending[index] = resolved
        fetchWhileAsking(pendingID)
        return resolved
    }

    /// File name and category for a URL, before the server has been asked.
    public func batchEntry(for url: URL, isSelected: Bool = true) -> BatchEntry {
        let name = LocalNames.name(from: url)
        return BatchEntry(url: url, fileName: name, categoryID: categoryID(for: name), isSelected: isSelected)
    }

    /// Fills in sizes for the batch window. Unknown sizes stay nil.
    public func sizes(for entries: [BatchEntry], context: RequestContext) async -> [UUID: Int64] {
        let transfer = dependencies.transfer
        var requests = entries.map { request($0.id, url: $0.url, context: context.ofPage(for: $0.url)) }.makeIterator()
        return await withTaskGroup(of: (UUID, Int64?).self) { group in
            func checkNext() {
                guard let request = requests.next() else { return }
                group.addTask { (request.id, try? await transfer.probe(request).totalBytes) }
            }
            for _ in 0..<6 { checkNext() }
            var sizes: [UUID: Int64] = [:]
            for await (id, size) in group {
                sizes[id] = size
                checkNext()
            }
            return sizes
        }
    }

    /// Adds the selected entries. A nil folder means each category's own folder.
    @discardableResult
    public func addBatch(_ entries: [BatchEntry], folder: URL?, categoryID: UUID?, start: BatchStart, context: RequestContext = .init()) -> [UUID] {
        let queue: DownloadQueue? = if case .queue(let id) = start { queue(id) } else { nil }
        let starts = queue.map { takesFilesNow($0.id) } ?? true
        let ids = entries.filter(\.isSelected).map { entry in
            let (url, login) = entry.url.separatingLogin
            let category = categoryID ?? entry.categoryID
            var item = DownloadItem(url: url, fileName: FileNames.sanitise(entry.fileName), folder: folder ?? self.folder(for: category),
                                    categoryID: category, context: context.ofPage(for: url), queueID: queue?.id, dateAdded: now)
            item.state = starts ? .waiting : .notStarted
            item.queuePosition = nextPosition(in: queue?.id)
            if let login { remember(login, for: item.id, at: url, saves: false) }
            if item.fileName == LocalNames.name(from: url) { guessedNames.insert(item.id) }
            items.append(item)
            return item.id
        }
        changed()
        return ids
    }

    // MARK: Steps shared with the browser

    func newPending(_ url: URL, origin: PendingDownload.Origin, context: RequestContext, name: String?) -> PendingDownload {
        var new = PendingDownload(url: url, origin: origin, context: context, fileName: "", folder: dependencies.downloadsFolder)
        setName(name.map(FileNames.sanitise) ?? LocalNames.name(from: url), of: &new)
        if name == nil { guessedNames.insert(new.id) }
        return new
    }

    /// Asks the user, or adds the download at once when settings say so.
    @discardableResult
    func ask(about new: PendingDownload) async -> PendingDownload {
        var new = new
        new.duplicateOf = items.first { $0.url == new.url && $0.media?.source == new.media?.source }?.id
        if let old = new.duplicateOf.flatMap(item), let choice = settings.duplicateChoice, choice != .openExisting || hasFile(old) {
            guard let resolved = apply(choice, to: new) else {
                forgetPending(new.id)
                return new
            }
            new = resolved
        }
        if new.duplicateOf == nil, !settings.showsFileInfo {
            add(new, start: .now)
            return new
        }
        pending.append(new)
        emit(.askAbout(new))
        if new.isChecking { await check(new.id) } else { fetchWhileAsking(new.id) }
        return pending.first { $0.id == new.id } ?? new
    }

    private func hasFile(_ item: DownloadItem) -> Bool {
        item.state.isFinished && FileManager.default.fileExists(atPath: item.fileURL.path)
    }

    /// Fills in what the server says about the file.
    func apply(_ result: ProbeResult, to pending: inout PendingDownload) {
        pending.isChecking = false
        pending.problem = nil
        pending.totalBytes = result.totalBytes
        pending.canResume = result.acceptsRanges
        if guessedNames.remove(pending.id) != nil, let name = result.suggestedName { setName(FileNames.sanitise(name), of: &pending) }
    }

    private func check(_ id: UUID) async {
        guard let asked = pending.first(where: { $0.id == id }), asked.media == nil else { return }
        guard asked.url.isWeb else {
            return changePending(id) {
                $0.isChecking = false
                $0.problem = .other("only http and https URLs can be downloaded")
            }
        }
        changePending(id) {
            $0.isChecking = true
            $0.problem = nil
        }
        let check = UUID()
        checks[id] = check
        let answer: Result<ProbeResult, DownloadFailure>
        do { answer = .success(try await dependencies.transfer.probe(request(id, url: asked.url, context: asked.context))) } catch {
            answer = .failure(HTTPSupport.failure(error))
        }
        guard checks[id] == check, let index = pending.firstIndex(where: { $0.id == id }) else { return }
        checks[id] = nil
        switch answer {
        case .success(let result):
            loginAccepted(id)
            apply(result, to: &pending[index])
            fetchWhileAsking(id)
        case .failure(let failure):
            pending[index].isChecking = false
            pending[index].problem = failure
        }
    }

    /// Starts fetching while "Download file info" is open.
    func fetchWhileAsking(_ id: UUID) {
        guard settings.fetchesWhileFileInfoIsOpen, !isShuttingDown, runs[id] == nil,
              let open = pending.first(where: { $0.id == id }), open.media == nil, open.duplicateOf == nil,
              !open.isChecking, open.problem == nil else { return }
        startTransfer(id, url: open.url, context: open.context)
    }

    /// Nil when the user already has what they want.
    private func apply(_ choice: DuplicateChoice, to pending: PendingDownload) -> PendingDownload? {
        var pending = pending
        guard let old = pending.duplicateOf.flatMap(item) else {
            pending.duplicateOf = nil
            return pending
        }
        pending.duplicateOf = nil
        switch choice {
        case .keepBoth:
            pending.fileName = freeName(pending.fileName, in: pending.folder)
        case .replace:
            replacements[pending.id] = old.id
            guessedNames.remove(pending.id)
            pending.fileName = old.fileName
            pending.folder = old.folder
            pending.categoryID = old.categoryID
        case .openExisting:
            if old.state.isFinished { dependencies.system.open(old.fileURL) } else { emit(.started(old.id)) }
            return nil
        }
        return pending
    }

    func add(_ pending: PendingDownload, start: StartChoice) {
        // An unfinished file can go at once. A finished one stays until the new file is complete.
        if let old = replacements[pending.id].flatMap(item), !old.state.isFinished {
            replacements[pending.id] = nil
            remove([old.id], movesFilesToTrash: false)
        }
        checks[pending.id] = nil
        let queue: DownloadQueue? = if case .later(let id?) = start { queue(id) } else { nil }
        let starts = start == .now || queue.map { takesFilesNow($0.id) } == true
        var item = DownloadItem(id: pending.id, url: pending.url, fileName: FileNames.sanitise(pending.fileName), folder: pending.folder,
                                categoryID: pending.categoryID, note: pending.note, totalBytes: pending.totalBytes,
                                sizeIsEstimate: pending.sizeIsEstimate, receivedBytes: pending.fetchedBytes, canResume: pending.canResume,
                                checkpoint: pendingCheckpoints.removeValue(forKey: pending.id), context: pending.context,
                                queueID: queue?.id, queuePosition: nextPosition(in: queue?.id), dateAdded: now, media: pending.media)
        item.state = starts ? .waiting : .notStarted
        items.append(item)
        startWaiting()
        if self.item(item.id)?.state.isActive != true { stopFetching(item.id) }
        changed()
    }

    /// Ends the transfer that ran while the user decided, because it is not this download's turn.
    private func stopFetching(_ id: UUID) {
        guard let item = item(id) else { return }
        let keepsData = item.canResume != false || item.checkpoint?.isComplete == true
        stopRun(id, keepsData ? .keepingData : .deletingData)
        change(id) {
            if !keepsData {
                $0.checkpoint = nil
                $0.receivedBytes = 0
            }
            if $0.state == .notStarted, $0.receivedBytes > 0 { $0.state = .paused }
        }
    }

    private func forgetPending(_ id: UUID) {
        stopRun(id, .deletingData)
        pendingCheckpoints[id] = nil
        replacements[id] = nil
        typedLogins[id] = nil
        guessedNames.remove(id)
        checks[id] = nil
    }

    // MARK: Names, categories, positions

    private func setName(_ name: String, of pending: inout PendingDownload) {
        let usesCategoryFolder = pending.folder == folder(for: pending.categoryID)
        if usesCategoryFolder {
            pending.categoryID = categoryID(for: name)
            pending.folder = folder(for: pending.categoryID)
        }
        pending.fileName = freeName(name, in: pending.folder)
    }

    /// The name the finished file will get when others are in its way.
    private func freeName(_ name: String, in folder: URL) -> String {
        FileNames.unique(name, in: folder, taken: Set(items.filter { !$0.state.isFinished && $0.folder == folder }.map(\.fileName)))
    }

    func categoryID(for name: String) -> UUID? {
        let type = LocalNames.fileType(name)
        return categories.first { $0.fileTypes.contains(type) }?.id
    }

    func folder(for categoryID: UUID?) -> URL { category(categoryID)?.folder ?? dependencies.downloadsFolder }

    func nextPosition(in queue: UUID?) -> Int {
        (items.lazy.filter { $0.queueID == queue }.map(\.queuePosition).max() ?? -1) + 1
    }
}

private extension RequestContext {
    /// The cookies of a list belong to the site of its page.
    func ofPage(for url: URL) -> RequestContext { sourcePage.map { moved(from: $0, to: url) } ?? self }
}
