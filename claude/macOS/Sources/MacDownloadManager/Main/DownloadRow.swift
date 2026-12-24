import DownloadCore
import Foundation

/// One line of the download list, with a sortable value for every column.
struct DownloadRow: Identifiable, Equatable, Sendable {
    enum Status: Equatable, Sendable {
        /// Percent and a bar, or the received size. Read live, so the row itself does not change four times a second.
        case downloading
        case plain(String)
        case problem(String)
    }

    let id: UUID
    let fileName: String
    let symbol: String
    let queueName: String
    let size: Int64
    let sizeText: String
    let status: Status
    let statusOrder: Double
    let lastTry: Date
    let lastTryText: String
    var isSelected = false
    /// Only filled in while the list is sorted by them.
    var secondsLeft = Double.infinity
    var bytesPerSecond = 0.0

    init(_ item: DownloadItem, queue: DownloadQueue?, category: DownloadCategory?) {
        id = item.id
        fileName = item.fileName
        symbol = category?.symbol.systemImage ?? "doc"
        queueName = item.state.isFinished ? "" : queue.map { Self.shortName($0.name) } ?? ""
        size = item.totalBytes ?? -1
        sizeText = Format.size(item.totalBytes, isEstimate: item.sizeIsEstimate)
        status = Self.status(of: item, queue: queue)
        statusOrder = Self.order(of: item.state) + (item.fraction ?? 0) / 2
        lastTry = item.lastTry ?? .distantPast
        lastTryText = item.lastTry == nil ? "Not started" : Format.date(item.lastTry)
    }

    /// "Main queue" becomes "Main": the column is already called "Queue".
    static func shortName(_ queueName: String) -> String {
        queueName.hasSuffix(" queue") ? String(queueName.dropLast(6)) : queueName
    }

    static func status(of item: DownloadItem, queue: DownloadQueue?) -> Status {
        switch item.state {
        // A queue also starts its paused files.
        case .notStarted, .waiting, .paused:
            if let queue, !queue.isRunning, let start = queue.schedule.startsAt { return .plain("Starts \(start.text)") }
            if item.state == .paused { return .plain(item.fraction.map { "Paused, \(Int($0 * 100))%" } ?? "Paused") }
            return .plain(item.state == .waiting ? "Waiting" : "Not started")
        case .connecting: return .plain("Connecting…")
        case .downloading: return .downloading
        case .joining: return .plain("Joining video and audio")
        case .retrying(let attempt, let limit, _, _): return .plain("Trying again, \(attempt) of \(limit)")
        case .urlExpired: return .problem("URL expired")
        case .failed(let failure): return .problem("Failed: \(Format.failure(failure))")
        case .finished: return .plain("Finished")
        }
    }

    private static func order(of state: DownloadState) -> Double {
        switch state {
        case .downloading, .joining: 0
        case .connecting: 1
        case .retrying: 2
        case .waiting: 3
        case .notStarted: 4
        case .paused: 5
        case .urlExpired: 6
        case .failed: 7
        case .finished: 8
        }
    }

    /// `ids` with `moving` taken out and put back before the row that was at `index`.
    static func reordered(_ ids: [UUID], moving: Set<UUID>, to index: Int) -> [UUID] {
        let before = ids[..<index].filter { !moving.contains($0) }
        let after = ids[index...].filter { !moving.contains($0) }
        return before + ids.filter(moving.contains) + after
    }
}

extension DownloadCategory.Symbol {
    /// SF Symbol name.
    var systemImage: String {
        switch self {
        case .compressed: "archivebox"
        case .documents: "doc.text"
        case .music: "music.note"
        case .programs: "square.grid.2x2"
        case .video: "play.rectangle"
        case .custom: "folder"
        }
    }
}

extension SidebarItem {
    /// Finished files have left their queue, even when they still remember which one it was.
    func contains(_ item: DownloadItem) -> Bool {
        switch self {
        case .all: true
        case .category(let id): item.categoryID == id
        case .unfinished: !item.state.isFinished
        case .finished: item.state.isFinished
        case .queues: item.queueID != nil && !item.state.isFinished
        case .queue(let id): item.queueID == id && !item.state.isFinished
        }
    }

    /// The files the list shows, in queue order for a queue and oldest first elsewhere.
    func files(in items: [DownloadItem], matching search: String) -> [DownloadItem] {
        let words = search.split(whereSeparator: \.isWhitespace)
        let found = items.filter { item in
            contains(item) && words.allSatisfy {
                item.fileName.localizedStandardContains($0) || item.note.localizedStandardContains($0)
                    || (item.url.host() ?? "").localizedStandardContains($0)
            }
        }
        guard case .queue = self else { return found }
        return found.sorted { $0.queuePosition < $1.queuePosition }
    }
}

extension DownloadItem {
    /// `fraction`, from the live numbers when there are some.
    func fraction(live: TransferProgress?) -> Double? {
        guard media == nil, let live, let total = live.total ?? totalBytes, total > 0 else { return fraction }
        return min(1, Double(live.received) / Double(total))
    }
}
