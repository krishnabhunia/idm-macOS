import Foundation

public enum Category: String, Codable, CaseIterable, Sendable {
    case compressed = "Compressed", documents = "Documents", music = "Music"
    case programs = "Programs", video = "Video"

    public static func detect(_ name: String) -> Category {
        switch (name as NSString).pathExtension.lowercased() {
        case "zip","gz","tgz","tar","rar","bz2","7z","xz","zst","lz","lzma": return .compressed
        case "mp3","flac","aac","wav","opus","ogg","m4a","aiff": return .music
        case "dmg","pkg","mpkg","iso","app","exe": return .programs
        case "mov","mp4","m4v","mkv","webm","avi","mpeg","mpg": return .video
        default: return .documents
        }
    }

    public var symbol: String {
        switch self {
        case .compressed: return "archivebox"
        case .documents: return "doc.text"
        case .music: return "music.note"
        case .programs: return "square.grid.2x2"
        case .video: return "play.rectangle"
        }
    }
}

public enum Status: String, Codable, Sendable {
    case queued = "Queued", running = "Downloading", paused = "Paused"
    case expired = "Link expired", failed = "Failed", finished = "Finished"

    public var canStart: Bool { self == .queued || self == .paused || self == .failed }
}

public enum FinishAction: String, Codable, CaseIterable, Sendable {
    case notify = "Notify me", reveal = "Show in Finder", none = "Do nothing"
}

public struct Download: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var source: URL
    public var destination: URL
    public var category: Category
    public var note: String
    public var queue: String?
    public var status: Status = .queued
    public var lastTry: Date?
    public var total: Int64?
    public var downloaded: Int64 = 0
    public var resumable: Bool?
    public var limit: Int64?
    public var onFinish: FinishAction = .notify
    public var failure: String?

    public init(source: URL, destination: URL, category: Category, note: String = "",
                queue: String? = nil, size: Int64? = nil) {
        id = UUID()
        self.source = source
        self.destination = destination
        self.category = category
        self.note = note
        self.queue = queue
        self.total = size
    }

    public var name: String { destination.lastPathComponent }
    public var fraction: Double? {
        if status == .finished { return 1 }
        guard let total, total > 0 else { return nil }
        return min(1, max(0, Double(downloaded) / Double(total)))
    }

    public func matches(_ filter: String) -> Bool {
        switch filter {
        case "All downloads": return true
        case "Finished": return status == .finished
        case "Unfinished": return status != .finished
        case "Queues": return queue != nil
        case "Main queue": return queue == "Main"
        case "Night queue": return queue == "Night"
        default: return category.rawValue == filter
        }
    }
}

public enum Link {
    public static func parse(_ string: String) -> URL? {
        let raw = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard raw.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              !raw.contains("\\"),
              var c = URLComponents(string: raw),
              let scheme = c.scheme?.lowercased(), ["http","https"].contains(scheme),
              let host = c.host, !host.isEmpty, c.user == nil, c.password == nil,
              (1...65535).contains(c.port ?? 443) else { return nil }
        c.fragment = nil
        return c.url
    }

    // Server and extension suggestions are leaf names, never user-selected paths.
    public static func fileName(_ suggestion: String?, url: URL) -> String {
        let raw = suggestion.flatMap { $0.isEmpty ? nil : $0 } ?? url.lastPathComponent
        let bad = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:\u{202e}"))
        let cleaned = raw.components(separatedBy: bad).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        guard !cleaned.isEmpty, cleaned.utf8.count <= 240, cleaned != "_" else { return "download" }
        return cleaned
    }
}

public struct Library: Codable, Sendable {
    public var items: [Download] = []
    public var schedules: [String: Date] = [:]
    public var folder: URL
    public var remembered: [String: URL] = [:]
    public var browsers: Set<String> = ["Safari", "Chrome", "Edge", "Firefox"]
    public var globalLimit: Int64?
    public var sharedLimit = false

    public init(folder: URL) { self.folder = folder }

    public func folder(for category: Category) -> URL {
        remembered[category.rawValue] ?? folder.appendingPathComponent(category.rawValue, isDirectory: true)
    }

    public func contains(_ source: URL, except: UUID? = nil) -> Bool {
        items.contains { $0.id != except && $0.source == source && $0.status != .finished }
    }

    public func reserved(_ url: URL, except: UUID? = nil) -> Bool {
        let path = url.standardizedFileURL.path
        return items.contains { $0.id != except && $0.destination.standardizedFileURL.path.caseInsensitiveCompare(path) == .orderedSame }
            || FileManager.default.fileExists(atPath: path)
    }

    public func available(_ proposed: URL) -> URL {
        let ext = proposed.pathExtension
        let base = proposed.deletingPathExtension().lastPathComponent
        var suffix = 1
        var candidate = proposed
        while reserved(candidate) {
            let name = "\(base) (\(suffix))" + (ext.isEmpty ? "" : ".\(ext)")
            candidate = proposed.deletingLastPathComponent().appendingPathComponent(name)
            suffix += 1
        }
        return candidate
    }

    public mutating func recoverInterrupted() {
        for i in items.indices where items[i].status == .running {
            items[i].status = .paused
        }
    }

    public mutating func dueQueues(at now: Date) -> [String] {
        let due = schedules.filter { $0.value <= now }.keys.sorted()
        for queue in due { schedules.removeValue(forKey: queue) }
        return due
    }

    public func targets(in queue: String?, start: Bool) -> [UUID] {
        items.filter {
            (queue == nil || $0.queue == queue) &&
            (start ? $0.status == .queued || $0.status == .paused : $0.status == .running)
        }.map(\.id)
    }

    public func effectiveLimit(for item: Download) -> Int64? {
        guard sharedLimit, let total = globalLimit, total > 0 else {
            return [item.limit, globalLimit].compactMap { $0 }.filter { $0 > 0 }.min()
        }
        let count = max(1, items.filter { $0.status == .running }.count)
        let share = max(1, total / Int64(count))
        return min(share, item.limit ?? share)
    }

    public func save(in root: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(self)
        let file = root.appendingPathComponent("library.json")
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    public static func load(from root: URL, defaultFolder: URL) throws -> Library {
        let url = root.appendingPathComponent("library.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return Library(folder: defaultFolder) }
        var library = try JSONDecoder().decode(Library.self, from: Data(contentsOf: url))
        library.recoverInterrupted()
        return library
    }
}
