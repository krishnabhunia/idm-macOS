import Foundation

/// A time of day in the user's time zone.
public struct ClockTime: Codable, Hashable, Sendable, Comparable {
    public var hour: Int
    public var minute: Int
    public init(_ hour: Int, _ minute: Int) { self.hour = hour; self.minute = minute }
    public var minutes: Int { hour * 60 + minute }
    public static func < (a: ClockTime, b: ClockTime) -> Bool { a.minutes < b.minutes }
    /// "01:00"
    public var text: String { String(format: "%02d:%02d", hour, minute) }
}

/// 1 = Sunday ... 7 = Saturday, as in `Calendar`.
public typealias Weekday = Int

public struct QueueSchedule: Codable, Hashable, Sendable {
    public var startsAt: ClockTime?
    /// May be earlier than `startsAt`: then it means the next morning.
    public var stopsAt: ClockTime?
    public var days: Set<Weekday>
    public init(startsAt: ClockTime? = nil, stopsAt: ClockTime? = nil, days: Set<Weekday> = Set(1...7)) {
        self.startsAt = startsAt; self.stopsAt = stopsAt; self.days = days
    }
}

public enum FinishAction: String, Codable, Hashable, Sendable, CaseIterable {
    case nothing, quit, sleep, shutDown
}

public struct DownloadQueue: Codable, Hashable, Sendable, Identifiable {
    public static let mainID = UUID(uuidString: "00000000-0000-0000-0000-00000000A001")!

    public var id: UUID
    public var name: String
    public var schedule: QueueSchedule
    public var isRunning: Bool
    /// Files at the same time.
    public var simultaneous: Int
    public var retries: Int
    public var whenDone: FinishAction
    /// Hold the Mac awake from now until the scheduled run has happened.
    public var keepsAwakeUntilRun: Bool
    /// Start of the last scheduled window that was handled (run or reported as missed).
    public var lastHandledWindow: Date?

    public var isMain: Bool { id == Self.mainID }

    public init(id: UUID = UUID(), name: String, schedule: QueueSchedule = .init(), isRunning: Bool = false,
                simultaneous: Int = 3, retries: Int = 10, whenDone: FinishAction = .nothing,
                keepsAwakeUntilRun: Bool = false, lastHandledWindow: Date? = nil) {
        self.id = id; self.name = name; self.schedule = schedule; self.isRunning = isRunning
        self.simultaneous = simultaneous; self.retries = retries; self.whenDone = whenDone
        self.keepsAwakeUntilRun = keepsAwakeUntilRun; self.lastHandledWindow = lastHandledWindow
    }

    public static var main: DownloadQueue { DownloadQueue(id: mainID, name: "Main queue", isRunning: true) }
}

public struct DownloadCategory: Codable, Hashable, Sendable, Identifiable {
    public enum Symbol: String, Codable, Hashable, Sendable { case compressed, documents, music, programs, video, custom }
    public var id: UUID
    public var name: String
    /// Lowercase, without the dot.
    public var fileTypes: [String]
    public var folder: URL
    public var symbol: Symbol

    public init(id: UUID = UUID(), name: String, fileTypes: [String], folder: URL, symbol: Symbol = .custom) {
        self.id = id; self.name = name; self.fileTypes = fileTypes; self.folder = folder; self.symbol = symbol
    }

    /// The five categories on board B11, in that order.
    public static func defaults(downloads: URL) -> [DownloadCategory] {
        func make(_ n: Int, _ name: String, _ types: String, _ symbol: Symbol) -> DownloadCategory {
            DownloadCategory(id: UUID(uuidString: "00000000-0000-0000-0000-00000000C00\(n)")!, name: name,
                             fileTypes: types.split(separator: " ").map(String.init),
                             folder: downloads.appendingPathComponent(name, isDirectory: true), symbol: symbol)
        }
        return [
            make(1, "Compressed", "zip rar 7z gz bz2 tar xz tgz", .compressed),
            make(2, "Documents", "pdf doc docx ppt pptx xls xlsx", .documents),
            make(3, "Music", "mp3 m4a flac wav aac", .music),
            make(4, "Programs", "dmg pkg iso", .programs),
            make(5, "Video", "mp4 mkv mov webm ts", .video),
        ]
    }
}

/// Who may log in where. The password is stored apart, by `CredentialStore`.
public struct SiteLogin: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    /// `files.example.org`, `files.example.org/staff/*` or `*.archive.example.edu`
    public var pattern: String
    public var userName: String
    public init(id: UUID = UUID(), pattern: String, userName: String) {
        self.id = id; self.pattern = pattern; self.userName = userName
    }
}

public struct Credential: Hashable, Sendable {
    public var userName: String
    public var password: String
    public init(userName: String, password: String) { self.userName = userName; self.password = password }
}

public struct ServerRule: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    /// `releases.ubuntu.com` or `*.example.org`
    public var host: String
    public var connections: Int
    public init(id: UUID = UUID(), host: String, connections: Int) {
        self.id = id; self.host = host; self.connections = connections
    }
}

public struct ProxySettings: Codable, Hashable, Sendable {
    public enum Mode: String, Codable, Hashable, Sendable { case system, none, custom }
    public enum Kind: String, Codable, Hashable, Sendable, CaseIterable { case http = "HTTP", https = "HTTPS", socks5 = "SOCKS5" }
    public var mode: Mode
    public var kind: Kind
    public var server: String
    public var port: Int
    public var userName: String
    /// Host names, `*.local` patterns allowed.
    public var exceptions: [String]
    public init(mode: Mode = .system, kind: Kind = .http, server: String = "", port: Int = 8080,
                userName: String = "", exceptions: [String] = ["localhost", "*.local"]) {
        self.mode = mode; self.kind = kind; self.server = server; self.port = port
        self.userName = userName; self.exceptions = exceptions
    }
    /// Key under which the proxy password is kept in `CredentialStore`.
    public static let passwordID = UUID(uuidString: "00000000-0000-0000-0000-00000000B001")!
}

/// Board B10. Limits are bytes per second.
public struct SpeedLimits: Codable, Hashable, Sendable {
    /// The on/off switch in the status bar.
    public var isOn: Bool
    public var limitsTotal: Bool
    public var total: Int64
    public var limitsEach: Bool
    public var each: Int64
    public var onlyBetween: Bool
    public var from: ClockTime
    public var until: ClockTime
    public init(isOn: Bool = false, limitsTotal: Bool = true, total: Int64 = 10_000_000, limitsEach: Bool = false,
                each: Int64 = 5_000_000, onlyBetween: Bool = false, from: ClockTime = .init(9, 0), until: ClockTime = .init(18, 0)) {
        self.isOn = isOn; self.limitsTotal = limitsTotal; self.total = total; self.limitsEach = limitsEach
        self.each = each; self.onlyBetween = onlyBetween; self.from = from; self.until = until
    }
}

public enum DuplicateChoice: String, Codable, Hashable, Sendable { case keepBoth, replace, openExisting }

public struct AppSettings: Codable, Hashable, Sendable {
    // General
    public var opensAtLogin = true
    public var keepsRunningWithoutWindow = true
    public var watchesClipboard = false
    public var showsFileInfo = true
    public var fetchesWhileFileInfoIsOpen = true
    public var showsStatusWindow = true
    public var showsFinishedWindow = true
    public var notifiesWhenFinished = true
    public var notifiesWhenFailed = true
    public var playsSound = false
    // Browsers
    public var capturesCategoryTypes = true
    /// Megabytes. Smaller files stay in the browser.
    public var smallestCaptureMB = 1
    public var showsVideoButton = true
    public var neverCaptureFrom: [String] = []
    // Connection
    public var connections = 8
    public var simultaneousOutsideQueues = 4
    public var serverRules: [ServerRule] = []
    public var secondsBeforeRetry = 5
    public var keepsMacAwake = true
    public var proxy = ProxySettings()
    // Others
    public var speed = SpeedLimits()
    /// Board B12: "When all downloads finish".
    public var whenAllFinish = FinishAction.nothing
    /// Set when the user ticks "Always do this" on board B4.
    public var duplicateChoice: DuplicateChoice?
    /// The queue last picked in "If you choose Download later, add it to". Nil means "No queue".
    public var queueForLater: UUID? = DownloadQueue.mainID

    public init() {}

    /// Missing keys keep their defaults, so settings from an older version still load.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ k: CodingKeys, _ d: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? d }
        let d = AppSettings()
        opensAtLogin = get(.opensAtLogin, d.opensAtLogin)
        keepsRunningWithoutWindow = get(.keepsRunningWithoutWindow, d.keepsRunningWithoutWindow)
        watchesClipboard = get(.watchesClipboard, d.watchesClipboard)
        showsFileInfo = get(.showsFileInfo, d.showsFileInfo)
        fetchesWhileFileInfoIsOpen = get(.fetchesWhileFileInfoIsOpen, d.fetchesWhileFileInfoIsOpen)
        showsStatusWindow = get(.showsStatusWindow, d.showsStatusWindow)
        showsFinishedWindow = get(.showsFinishedWindow, d.showsFinishedWindow)
        notifiesWhenFinished = get(.notifiesWhenFinished, d.notifiesWhenFinished)
        notifiesWhenFailed = get(.notifiesWhenFailed, d.notifiesWhenFailed)
        playsSound = get(.playsSound, d.playsSound)
        capturesCategoryTypes = get(.capturesCategoryTypes, d.capturesCategoryTypes)
        smallestCaptureMB = get(.smallestCaptureMB, d.smallestCaptureMB)
        showsVideoButton = get(.showsVideoButton, d.showsVideoButton)
        neverCaptureFrom = get(.neverCaptureFrom, d.neverCaptureFrom)
        connections = get(.connections, d.connections)
        simultaneousOutsideQueues = get(.simultaneousOutsideQueues, d.simultaneousOutsideQueues)
        serverRules = get(.serverRules, d.serverRules)
        secondsBeforeRetry = get(.secondsBeforeRetry, d.secondsBeforeRetry)
        keepsMacAwake = get(.keepsMacAwake, d.keepsMacAwake)
        proxy = get(.proxy, d.proxy)
        speed = get(.speed, d.speed)
        whenAllFinish = get(.whenAllFinish, d.whenAllFinish)
        duplicateChoice = (try? c.decodeIfPresent(DuplicateChoice.self, forKey: .duplicateChoice)) ?? nil
        queueForLater = (try? c.decodeIfPresent(UUID.self, forKey: .queueForLater)) ?? nil
    }
}
