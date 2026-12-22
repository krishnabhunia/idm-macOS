import Foundation

extension DownloadManager {
    // MARK: Downloads

    public var captureRules: CaptureRules {
        CaptureRules(captures: settings.capturesCategoryTypes, fileTypes: categories.flatMap(\.fileTypes),
                     smallestBytes: smallestCapture, excludedSites: settings.neverCaptureFrom, showsVideoButton: settings.showsVideoButton)
    }

    private var smallestCapture: Int64 { Int64(settings.smallestCaptureMB) * 1_000_000 }

    /// Decides about a download the browser offers. Answers within 8 seconds: browsers hold a download for 15 at most.
    /// Returns nil when the app took it, else why the browser should keep it.
    public func offer(_ download: CapturedDownload, browser: String) async -> DeclineReason? {
        let (url, login) = download.url.separatingLogin
        guard url.isWeb else { return .onlyBrowserCanFetch }
        let context = RequestContext(referrer: download.referrer, userAgent: download.userAgent, sourcePage: download.page, cookies: download.cookies)
        let name = download.fileName.map { ($0 as NSString).lastPathComponent }
        var new = newPending(url, origin: .browser(browser), context: context, name: name)
        if let login { remember(login, for: new.id, at: url, saves: false) }
        // The user went back to the page to get a new URL for this one.
        let expired = expiredItem(named: name ?? LocalNames.name(from: url), at: url, page: download.page)
        let isWanted = download.askedByUser || expired != nil
        // Firefox may know only the type.
        let typedName = name ?? FileNames.suggested(disposition: nil, url: url, mimeType: download.mimeType) ?? new.fileName

        guard isWanted || isCaptured(download, name: typedName) else { return drop(new, .leftToBrowser) }
        if isAlreadyHere(url) { return drop(new, nil) }
        guard let result = await probe(request(new.id, url: url, context: context)), isOffered(download, result) else {
            return drop(new, .onlyBrowserCanFetch)
        }
        guard isWanted || result.totalBytes ?? .max >= smallestCapture else { return drop(new, .leftToBrowser) }
        if let expired, isSurelyTheSame(result, named: name ?? LocalNames.name(from: url), for: expired),
           await use(result, of: url, context: context, for: expired) == .continued { return drop(new, nil) }
        // A second click may have been faster.
        if isAlreadyHere(url) { return drop(new, nil) }
        if let open = pending.firstIndex(where: { $0.url == url && $0.media == nil }) {
            // The app could not check this URL by itself. With what the browser sent, it can.
            let id = pending[open].id
            checks[id] = nil
            typedLogins[id] = typedLogins[new.id] ?? typedLogins[id]
            pending[open].context = context
            pending[open].origin = new.origin
            apply(result, to: &pending[open])
            emit(.askAbout(pending[open]))
            fetchWhileAsking(id)
            return drop(new, nil)
        }
        apply(result, to: &new)
        await ask(about: new)
        return nil
    }

    /// The same URL is being asked about, or was added a moment ago: a double-click is one download.
    private func isAlreadyHere(_ url: URL) -> Bool {
        if let open = pending.first(where: { $0.url == url && $0.media == nil && !$0.isChecking && $0.problem == nil }) {
            emit(.askAbout(open))
            return true
        }
        return items.contains {
            $0.url == url && $0.media == nil && now.timeIntervalSince($0.dateAdded) < 5 && ($0.state.isActive || $0.isInTurn || $0.state.isFinished)
        }
    }

    private func drop(_ new: PendingDownload, _ reason: DeclineReason?) -> DeclineReason? {
        typedLogins[new.id] = nil
        guessedNames.remove(new.id)
        return reason
    }

    private func isCaptured(_ download: CapturedDownload, name: String) -> Bool {
        let addresses = [download.url, download.finalURL, download.page].compactMap(\.self)
        return settings.capturesCategoryTypes && categoryID(for: name) != nil && download.size ?? .max >= smallestCapture &&
            !settings.neverCaptureFrom.contains { site in addresses.contains(where: SitePattern(site).matches) }
    }

    /// The download this file may continue: with the same name from the same site, or with another name from the same page.
    /// Then `use` still has to find that it is the same file, which it can only do for a renamed one that has some data.
    private func expiredItem(named name: String, at url: URL, page: URL?) -> UUID? {
        let asked = items.filter { $0.id == awaitsNewURL && $0.media == nil && !$0.state.isFinished }
        let expired = items.filter { item in
            let hosts = [item.url.host, item.context.sourcePage?.host].compactMap { $0?.lowercased() }
            return item.state == .urlExpired && [url.host, page?.host].contains { hosts.contains($0?.lowercased() ?? "") }
        }
        return ((asked + expired).first { $0.fileName == name } ?? (asked + expired).first {
            page != nil && $0.context.sourcePage == page && $0.receivedBytes > 0 && LocalNames.fileType($0.fileName) == LocalNames.fileType(name)
        })?.id
    }

    /// Parts of one archive have the same size, so under another name only the same strong ETag proves the same file.
    private func isSurelyTheSame(_ new: ProbeResult, named name: String, for id: UUID) -> Bool {
        guard let item = item(id), item.fileName != name, id != awaitsNewURL else { return true }
        return item.checkpoint?.validator.hasStrongETag == true && item.checkpoint?.validator.etag == new.validator.etag
    }

    /// Nil when the server does not answer in time or refuses.
    private func probe(_ request: TransferRequest) async -> ProbeResult? {
        await withTaskGroup(of: ProbeResult?.self) { [transfer = dependencies.transfer, offerTimeout] group in
            group.addTask { try? await transfer.probe(request) }
            group.addTask {
                try? await Task.sleep(for: offerTimeout)
                return nil
            }
            let first = await group.next()
            group.cancelAll()
            return first ?? nil
        }
    }

    /// False when the app gets something else than the browser did, such as a login page instead of the file.
    private func isOffered(_ download: CapturedDownload, _ result: ProbeResult) -> Bool {
        func isPage(_ type: String?) -> Bool { ["text/html", "application/xhtml"].contains { type?.lowercased().hasPrefix($0) == true } }
        if isPage(result.mimeType), !isPage(download.mimeType) { return false }
        guard let offered = download.size, offered > 0, let size = result.totalBytes else { return true }
        return offered == size
    }

    // MARK: Video and audio

    /// Looks at a video or audio a browser found and adds it to `foundMedia`.
    @discardableResult
    public func report(_ media: MediaReport) async -> FoundMedia? {
        // A stream and one of its qualities are the same video.
        let known = foundMedia.first { found in
            mediaReports[found.id]?.url == media.url || found.parts.contains(media.url) || found.variants.contains { $0.source.urls.contains(media.url) }
        }
        // Looked at again when a live stream may have ended, or the browser has new cookies.
        if let known, mediaReports[known.id]?.url != media.url || (known.problem == nil && mediaReports[known.id]?.cookies == media.cookies) { return known }
        if let inspection = inspections[media.url] { return await inspection.value }
        let context = RequestContext(referrer: media.referrer, userAgent: media.userAgent, sourcePage: media.page, cookies: media.cookies)
        let inspection = Task { [fetcher = dependencies.media] in
            try? await fetcher.inspect(media.url, title: media.title, page: media.page, context: context)
        }
        inspections[media.url] = inspection
        let found = await inspection.value
        inspections[media.url] = nil
        guard var found else { return known }
        if let known, let index = foundMedia.firstIndex(where: { $0.id == known.id }) {
            found.id = known.id
            foundMedia[index] = found
            mediaReports[found.id] = media
            return found
        }
        foundMedia.insert(found, at: 0)
        mediaReports[found.id] = media
        for old in foundMedia.dropFirst(50) { mediaReports[old.id] = nil }
        foundMedia = Array(foundMedia.prefix(50))
        emit(.mediaFound(found))
        return found
    }

    public func proposeMedia(_ mediaID: UUID, variantID: String) async {
        guard let media = foundMedia.first(where: { $0.id == mediaID }), let variant = media.variants.first(where: { $0.id == variantID }),
              let url = variant.source.urls.first else { return }
        // A dot in the title is not a file type.
        let name = FileNames.sanitise(media.title) + "." + variant.container
        if case .file = variant.source {
            await propose(url, origin: .media, context: media.context, suggestedName: name)
            return
        }
        var new = newPending(url, origin: .media, context: media.context, name: name)
        new.isChecking = false
        new.canResume = true
        new.totalBytes = variant.size
        new.sizeIsEstimate = true
        new.media = MediaPlan(source: variant.source, container: variant.container)
        await ask(about: new)
    }

    public func clearFoundMedia() {
        foundMedia = []
        mediaReports = [:]
    }
}

extension MediaSource {
    /// The main one first.
    var urls: [URL] {
        switch self {
        case .file(let url), .dash(let url, _, _): [url]
        case .hls(let video, let audio): [video, audio].compactMap(\.self)
        }
    }
}
