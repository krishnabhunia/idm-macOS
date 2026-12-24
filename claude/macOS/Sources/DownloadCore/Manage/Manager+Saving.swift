import Foundation

/// Everything that is kept between launches. Cookies and passwords are not part of it.
struct SavedState: Codable, Sendable {
    var version = 1
    /// Some entries could not be read. Not saved.
    var isDamaged = false
    var savedAt: Date
    var items: [DownloadItem]
    var queues: [DownloadQueue]
    var categories: [DownloadCategory]
    var logins: [SiteLogin]
    var settings: AppSettings
    var replacements: [UUID: UUID]
    var missedQueues: [UUID]
}

extension SavedState {
    /// One damaged entry does not cost the others.
    private struct Entry<Value: Decodable>: Decodable {
        var value: Value?
        init(from decoder: any Decoder) { value = try? Value(from: decoder) }
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        var isDamaged = false
        func list<T: Decodable>(_ key: CodingKeys) throws -> [T] {
            let entries = try values.decode([Entry<T>].self, forKey: key)
            if entries.contains(where: { $0.value == nil }) { isDamaged = true }
            return entries.compactMap(\.value)
        }
        version = try values.decode(Int.self, forKey: .version)
        savedAt = try values.decode(Date.self, forKey: .savedAt)
        items = try list(.items)
        queues = try list(.queues)
        categories = try list(.categories)
        logins = try list(.logins)
        settings = try values.decode(AppSettings.self, forKey: .settings)
        replacements = try values.decode([UUID: UUID].self, forKey: .replacements)
        missedQueues = try values.decode([UUID].self, forKey: .missedQueues)
        self.isDamaged = isDamaged
    }

    private enum CodingKeys: String, CodingKey {
        case version, savedAt, items, queues, categories, logins, settings, replacements, missedQueues
    }
}

/// Reads and writes `state.json`, away from the main actor.
actor StateStore {
    private let folder: URL
    private var file: URL { folder.appendingPathComponent("state.json") }

    init(folder: URL) { self.folder = folder }

    /// When not everything can be read, the file is kept under another name. `damaged` is the folder for its unfinished data.
    func load(at now: Date) -> (state: SavedState?, damaged: URL?) {
        guard FileManager.default.fileExists(atPath: file.path) else { return (nil, nil) }
        let state = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(SavedState.self, from: $0) }
        if let state, !state.isDamaged { return (state, nil) }
        let stamp = now.formatted(Date.ISO8601FormatStyle().year().month().day().time(includingFractionalSeconds: false).timeSeparator(.omitted))
        let copy = folder.appendingPathComponent(FileNames.unique("state-damaged-\(stamp).json", in: folder))
        try? FileManager.default.copyItem(at: file, to: copy)
        return (state, folder.appendingPathComponent(FileNames.unique("Parts-damaged-\(stamp)", in: folder), isDirectory: true))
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
        let (saved, damaged) = await store.load(at: now)
        if let saved { restore(saved) }
        isLoading = false
        clearLeftovers(keepsIn: damaged)
        tick()
        changed()
    }

    /// Pauses transfers and saves. Call before quitting.
    public func shutdown() async {
        guard !isShuttingDown else { return }
        finishWaitsForAnswer = false
        // The browser has given these up, so they stay in the list until the user decides.
        for open in pending where open.duplicateOf == nil {
            guard case .browser = open.origin else { continue }
            pending.removeAll { $0.id == open.id }
            replacements[open.id] = nil
            add(open, start: .later(queue: nil))
        }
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

    var savedState: SavedState {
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
        for item in items where item.queueID.map({ queue($0) == nil }) ?? false { change(item.id) { $0.queueID = nil } }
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
