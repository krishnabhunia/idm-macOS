import Foundation

/// Everything that is kept between launches. Cookies and passwords are not part of it.
struct SavedState: Codable, Sendable {
    var version = 1
    var savedAt: Date
    var items: [DownloadItem]
    var queues: [DownloadQueue]
    var categories: [DownloadCategory]
    var logins: [SiteLogin]
    var settings: AppSettings
    var replacements: [UUID: UUID]
    var missedQueues: [UUID]
}

/// Reads and writes `state.json`, away from the main actor.
actor StateStore {
    private let folder: URL
    private var file: URL { folder.appendingPathComponent("state.json") }

    init(folder: URL) { self.folder = folder }

    /// A file that cannot be read is kept under another name.
    func load(at now: Date) -> SavedState? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        if let data = try? Data(contentsOf: file), let state = try? JSONDecoder().decode(SavedState.self, from: data) { return state }
        let stamp = now.formatted(Date.ISO8601FormatStyle().year().month().day().time(includingFractionalSeconds: false).timeSeparator(.omitted))
        let copy = folder.appendingPathComponent(LocalNames.unique("state-damaged-\(stamp).json") { LocalNames.exists($0, in: folder) })
        try? FileManager.default.moveItem(at: file, to: copy)
        return nil
    }

    func save(_ state: SavedState) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(state).write(to: file, options: .atomic)
    }
}

extension DownloadManager {
    /// Loads saved state and continues what was running when the app last quit. Call once.
    public func start() async {
        guard !hasStarted else { return }
        hasStarted = true
        isLoading = true
        if let saved = await store.load(at: now) { restore(saved) }
        isLoading = false
        let unfinished = Set(items.filter { !$0.state.isFinished }.map(\.id.uuidString))
        deleteParts { !unfinished.contains(String($0.prefix(36))) }
        tick()
        changed()
    }

    /// Pauses transfers and saves. Call before quitting.
    public func shutdown() async {
        guard !isShuttingDown else { return }
        isShuttingDown = true
        for open in pending { stopRun(open.id, .deletingData) }
        for id in runs.keys { stopRun(id, .keepingData) }
        for run in runs.values { await run.ended?.value }
        pending = []
        progress = [:]
        updateKeepsAwake()
        saveTask?.cancel()
        saveTask = nil
        await store.save(savedState)
    }

    /// Saves about a second from now, together with whatever else changes until then.
    func scheduleSave() {
        guard saveTask == nil, !isShuttingDown else { return }
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, !Task.isCancelled else { return }
            saveTask = nil
            await store.save(savedState)
        }
    }

    private var savedState: SavedState {
        SavedState(savedAt: now, items: items, queues: queues, categories: categories, logins: logins, settings: settings,
                   replacements: replacements, missedQueues: missedQueues)
    }

    private func restore(_ saved: SavedState) {
        // A browser may already have sent something.
        items = saved.items + items
        queues = saved.queues
        if queue(DownloadQueue.mainID) == nil { queues.insert(.main, at: 0) }
        categories = saved.categories
        logins = saved.logins
        settings = saved.settings
        replacements = saved.replacements.merging(replacements) { old, _ in old }
        missedQueues = saved.missedQueues.filter { queue($0) != nil }
        // A stop time that passed while the app was closed still counts.
        lastTick = saved.savedAt
        for item in items where item.state.isActive || item.isInTurn {
            change(item.id) {
                $0.state = .waiting
                if $0.media == nil { $0.receivedBytes = $0.checkpoint?.receivedBytes ?? 0 }
            }
            continuing.insert(item.id)
            if let queue = item.queueID.flatMap(queue), !queue.isRunning { startsNow.insert(item.id) }
        }
        for queue in queues where queue.isRunning && !queue.isMain && !items(inQueue: queue.id).contains(where: \.isInTurn) {
            changeQueue(queue.id) { $0.isRunning = false }
        }
    }
}
