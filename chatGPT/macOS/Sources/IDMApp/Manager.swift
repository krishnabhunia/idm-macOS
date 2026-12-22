import AppKit
import Combine
import Foundation
import IDMCore
import TransferKit
import UserNotifications

enum Tool: String, Identifiable {
    case scheduler, batch, media, speed, logins, settings
    var id: String { rawValue }
}

struct FilePrompt: Identifiable {
    let id = UUID()
    var url: URL?
    var request: BrowserRequest?
    var repair: Download?
    var size: Int64?
}

@MainActor
final class Manager: ObservableObject {
    @Published private(set) var library: Library
    @Published private(set) var progress: [UUID: TransferProgress] = [:]
    @Published private(set) var active: [UUID: HTTPTransfer] = [:]
    @Published private(set) var media: [MediaChoice] = []
    @Published var selection: UUID?
    @Published var filter = "All downloads"
    @Published var showDetails = true
    @Published var prompt: FilePrompt?
    @Published var tool: Tool?
    @Published var message: String?
    @Published var issue: String?

    private let root: URL
    private var pending: [BrowserRequest] = []
    private let inbox: BrowserInbox
    private var clock: Timer?
    private var messageTask: Task<Void, Never>?
    private var lastSave = Date()
    private var quitting = false
    var bringForward: () -> Void = {}

    convenience init() throws {
        let fm = FileManager.default
        let root = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                          appropriateFor: nil, create: true).appendingPathComponent("IDM", isDirectory: true)
        let downloads = try fm.url(for: .downloadsDirectory, in: .userDomainMask,
                                   appropriateFor: nil, create: true)
        try self.init(root: root, downloads: downloads, inbox: BrowserInbox())
    }

    init(root: URL, downloads: URL, inbox: BrowserInbox) throws {
        self.root = root
        self.inbox = inbox
        library = try Library.load(from: root, defaultFolder: downloads)
        selection = library.items.first?.id
        try library.save(in: root)
    }

    var selected: Download? { library.items.first { $0.id == selection } }
    var queue: String {
        switch filter {
        case "Main queue": return "Main"
        case "Night queue": return "Night"
        default: return selected?.queue ?? "Main"
        }
    }

    func begin() {
        inbox.start(isEnabled: { [weak self] browser in
            self?.library.browsers.contains(browser) == true
        }, onDownload: { [weak self] request in
            guard let self else { return }
            self.pending.append(request)
            self.presentNext()
        }, onMedia: { [weak self] items in
            guard let self else { return }
            for entry in items where self.library.browsers.contains(entry.browser) {
                self.media.removeAll { $0.url == entry.url }
                self.media.insert(MediaChoice(url: entry.url, name: entry.name, format: entry.format,
                                              quality: entry.quality, size: entry.size), at: 0)
            }
            if self.media.count > 250 { self.media.removeLast(self.media.count - 250) }
            if self.prompt == nil && self.tool == nil { self.tool = .media }
            self.bringForward()
        })
        clock = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        tick()
    }

    func shutdown() {
        quitting = true
        clock?.invalidate()
        if let request = prompt?.request { _ = request.finish(accepted: false) }
        for request in pending { _ = request.finish(accepted: false) }
        inbox.stop()
        pause(queue: nil)
        persist()
    }

    private func tick() {
        guard !quitting else { return }
        if let request = prompt?.request, !request.isPending {
            prompt = nil
            inform("The browser request expired. Check \(request.browser) for this download.")
        }
        presentNext()
        let now = Date()
        if library.schedules.values.contains(where: { $0 <= now }) {
            let due = library.dueQueues(at: now)
            for name in due { startQueue(name) }
            persist()
        }
        if !active.isEmpty && now.timeIntervalSince(lastSave) > 5 { persist() }
    }

    private func presentNext() {
        guard prompt == nil, tool == nil, !quitting else { return }
        while !pending.isEmpty {
            let request = pending.removeFirst()
            guard request.isPending else { continue }
            guard library.browsers.contains(request.browser) else {
                _ = request.finish(accepted: false)
                continue
            }
            prompt = FilePrompt(url: request.url, request: request, size: request.size)
            bringForward()
            return
        }
    }

    func inform(_ text: String) {
        messageTask?.cancel()
        message = text
        messageTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if !Task.isCancelled { self?.message = nil }
        }
    }

    @discardableResult
    private func persist() -> Bool {
        do {
            try library.save(in: root)
            lastSave = Date()
            return true
        } catch {
            issue = "Could not save download history. \(error.localizedDescription)"
            return false
        }
    }

    func select(_ id: UUID?) {
        selection = id
        showDetails = true
    }

    func changeFilter(_ name: String) {
        filter = name
        if selected?.matches(name) != true {
            selection = library.items.first(where: { $0.matches(name) })?.id
        }
        showDetails = true
    }

    func dismissPrompt() {
        if let request = prompt?.request, request.finish(accepted: false) {
            inform("\(request.browser) will handle this download.")
        }
        prompt = nil
        presentNext()
    }

    func review(_ url: URL? = nil) {
        guard prompt == nil else { inform("Finish the open download prompt first."); return }
        prompt = FilePrompt(url: url, size: media.first(where: { $0.url == url })?.size)
    }

    func repair(_ item: Download) {
        guard prompt == nil else { inform("Finish the open download prompt first."); return }
        prompt = FilePrompt(url: item.source, repair: item, size: item.total)
    }

    func accept(_ form: FilePrompt, source: URL, destination: URL, category: Category,
                note: String, remember: Bool, queue: String?) -> String? {
        guard prompt?.id == form.id else { return "This prompt has expired." }
        if let existing = form.repair, existing.status == .expired && existing.source == source {
            return "Replace the expired address with a fresh link."
        }
        guard !library.contains(source, except: form.repair?.id) else {
            return "This URL is already in the list of unfinished downloads."
        }
        guard !library.reserved(destination, except: form.repair?.id) else {
            return "This destination already exists. Choose a different name or folder."
        }
        let before = library
        var item = Download(source: source, destination: destination, category: category,
                            note: note, queue: queue ?? form.repair?.queue, size: form.size)
        if let old = form.repair {
            guard let i = index(old.id), active[old.id] == nil else { return "This transfer is no longer available." }
            item.onFinish = old.onFinish
            item.limit = old.limit
            library.items.remove(at: i)
        }
        if remember { library.remembered[category.rawValue] = destination.deletingLastPathComponent() }
        library.items.insert(item, at: 0)
        // Secure a durable entry before releasing the browser's original request.
        guard persist() else { library = before; return "Check the download history location and try again." }
        if let request = form.request, !request.finish(accepted: true) {
            library = before
            persist()
            prompt = nil
            inform("The request is no longer available. Check \(request.browser).")
            return nil
        }
        if let old = form.repair { discardParts(old.id); progress[old.id] = nil }
        prompt = nil
        filter = "All downloads"
        select(item.id)
        if queue == nil { start(item.id) }
        presentNext()
        return nil
    }

    func addMany(_ urls: [URL]) {
        var added: [UUID] = []
        for url in urls {
            guard let source = IDMCore.Link.parse(url.absoluteString), !library.contains(source) else { continue }
            let name = IDMCore.Link.fileName(nil, url: source)
            let kind = Category.detect(name)
            let path = library.available(library.folder(for: kind).appendingPathComponent(name))
            let file = Download(source: source, destination: path, category: kind)
            library.items.insert(file, at: 0)
            added.append(file.id)
        }
        if let first = added.first {
            filter = "All downloads"
            select(first)
            for id in added { start(id) }
        }
        inform("Added \(added.count) downloads. Skipped \(urls.count - added.count) duplicates or invalid links.")
    }

    private func index(_ id: UUID) -> Int? { library.items.firstIndex { $0.id == id } }
    private func parts(_ id: UUID) -> URL {
        root.appendingPathComponent("Parts", isDirectory: true).appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private func discardParts(_ id: UUID) {
        let url = parts(id)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do { try FileManager.default.removeItem(at: url) }
        catch { issue = "Could not remove IDM’s temporary files. \(error.localizedDescription)" }
    }

    func start(_ id: UUID) {
        guard let i = index(id), library.items[i].status.canStart, active[id] == nil, !quitting else { return }
        let item = library.items[i]
        do {
            try FileManager.default.createDirectory(at: item.destination.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
        } catch {
            library.items[i].status = .failed
            library.items[i].failure = error.localizedDescription
            persist()
            return
        }
        let engine = HTTPTransfer(request: URLRequest(url: item.source), destination: item.destination,
                                  partialDirectory: parts(id), speedLimit: library.effectiveLimit(for: item),
                                  credential: { SiteLogins.credential(for: item.source) })
        active[id] = engine
        progress[id] = nil
        library.items[i].status = .running
        library.items[i].lastTry = Date()
        library.items[i].failure = nil
        rebalance()
        persist()
        Task { [weak self] in
            do {
                try await engine.run { [weak self] report in
                    DispatchQueue.main.async { [weak self] in
                        self?.record(report, id: id, engine: engine)
                    }
                }
                self?.complete(id, error: nil)
            } catch {
                self?.complete(id, error: error)
            }
        }
    }

    private func record(_ report: TransferProgress, id: UUID, engine: HTTPTransfer) {
        guard active[id] === engine, let i = index(id) else { return }
        progress[id] = report
        library.items[i].downloaded = report.downloaded
        library.items[i].total = report.total
        library.items[i].resumable = report.resumable
    }

    private func complete(_ id: UUID, error: Error?) {
        active[id] = nil
        defer { rebalance() }
        guard let i = index(id) else { discardParts(id); return }
        if let error {
            if error is CancellationError || library.items[i].status == .paused {
                library.items[i].status = .paused
            } else {
                if let transferError = error as? TransferError, case .expired = transferError {
                    library.items[i].status = .expired
                } else {
                    library.items[i].status = .failed
                }
                library.items[i].failure = error.localizedDescription
            }
        } else {
            let file = library.items[i].destination
            let bytes = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize
            let length = bytes.map { Int64($0) } ?? library.items[i].total ?? library.items[i].downloaded
            library.items[i].total = length
            library.items[i].downloaded = length
            library.items[i].status = .finished
            discardParts(id)
            if !quitting { finished(library.items[i]) }
        }
        if selected?.matches(filter) != true { changeFilter(filter) }
        persist()
    }

    private func finished(_ item: Download) {
        switch item.onFinish {
        case .reveal: NSWorkspace.shared.activateFileViewerSelecting([item.destination])
        case .notify:
            inform("\(item.name) finished.")
            guard Bundle.main.bundleIdentifier != nil else { return }
            let center = UNUserNotificationCenter.current()
            center.requestAuthorization(options: [.alert, .sound]) { allowed, _ in
                guard allowed else { return }
                let content = UNMutableNotificationContent()
                content.title = "Download finished"
                content.body = item.name
                center.add(UNNotificationRequest(identifier: item.id.uuidString, content: content, trigger: nil))
            }
        case .none: break
        }
    }

    func pause(_ id: UUID) {
        guard let i = index(id), library.items[i].status == .running else { return }
        library.items[i].status = .paused
        active[id]?.cancel()
        rebalance()
        persist()
    }

    func pause(queue: String?) {
        for id in library.targets(in: queue, start: false) { pause(id) }
    }

    func startQueue(_ name: String) {
        for id in library.targets(in: name, start: true) { start(id) }
    }

    func schedule(_ queue: String, _ date: Date?) {
        library.schedules[queue] = date
        persist()
    }

    func updateSettings(_ folder: URL, _ browsers: Set<String>) {
        library.folder = folder
        library.browsers = browsers
        media.removeAll()
        persist()
    }

    func setGlobalLimit(_ limit: Int64?, shared: Bool) {
        library.sharedLimit = shared
        setLimit(limit)
    }

    private func rebalance() {
        if library.sharedLimit && library.globalLimit != nil { applyLimits() }
    }

    func setLimit(_ limit: Int64?, for id: UUID? = nil) {
        if let id {
            guard let i = index(id) else { return }
            library.items[i].limit = limit
        } else { library.globalLimit = limit }
        applyLimits()
        persist()
    }

    private func applyLimits() {
        for item in library.items where item.status == .running {
            active[item.id]?.setSpeedLimit(library.effectiveLimit(for: item))
        }
    }

    func setFinishAction(_ action: FinishAction, for id: UUID) {
        guard let i = index(id) else { return }
        library.items[i].onFinish = action
        persist()
    }

    func remove(_ item: Download, cancel: Bool) {
        let alert = NSAlert()
        alert.messageText = cancel ? "Cancel download?" : "Delete download entry?"
        alert.informativeText = item.status == .finished
            ? "Remove “\(item.name)” from the list? The saved file will stay on your Mac."
            : "This stops “\(item.name)” in IDM and removes the entry and its partial data. Your browser won’t take over."
        alert.addButton(withTitle: item.status == .running ? "Keep downloading" : "Keep")
        alert.addButton(withTitle: cancel ? "Cancel download" : "Delete entry").hasDestructiveAction = true
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        if let engine = active[item.id] { engine.cancel() } else { discardParts(item.id) }
        library.items.removeAll { $0.id == item.id }
        rebalance()
        progress[item.id] = nil
        if prompt?.repair?.id == item.id { prompt = nil }
        changeFilter(filter)
        persist()
    }

    func clearFinished() {
        let alert = NSAlert()
        alert.messageText = "Clear finished downloads?"
        alert.informativeText = "Remove completed entries from the list? Saved files will stay on your Mac."
        alert.addButton(withTitle: "Keep")
        alert.addButton(withTitle: "Clear finished").hasDestructiveAction = true
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        for item in library.items where item.status == .finished { progress[item.id] = nil }
        library.items.removeAll { $0.status == .finished }
        changeFilter(filter)
        persist()
    }
}
