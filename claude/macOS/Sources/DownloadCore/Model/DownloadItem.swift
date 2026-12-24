import Foundation

/// One part of a file, fetched by one connection. `end` is inclusive. It is nil when the size is unknown.
public struct Segment: Codable, Hashable, Sendable, Identifiable {
    public var index: Int
    public var start: Int64
    public var end: Int64?
    public var received: Int64

    public var id: Int { index }
    public var length: Int64? { end.map { $0 - start + 1 } }
    public var isComplete: Bool { length.map { received >= $0 } ?? false }

    public init(index: Int, start: Int64, end: Int64?, received: Int64 = 0) {
        self.index = index
        self.start = start
        self.end = end
        self.received = received
    }
}

/// What the server says identifies this exact version of the file.
public struct ResourceValidator: Codable, Hashable, Sendable {
    public var etag: String?
    public var lastModified: String?

    public init(etag: String? = nil, lastModified: String? = nil) {
        self.etag = etag
        self.lastModified = lastModified
    }

    /// A weak ETag (`W/"..."`) does not promise identical bytes.
    public var hasStrongETag: Bool { etag.map { !$0.hasPrefix("W/") && !$0.isEmpty } ?? false }
    /// Value for `If-Range`: a strong ETag, else Last-Modified, else nil.
    public var ifRangeValue: String? { hasStrongETag ? etag : lastModified }
}

/// Everything needed to continue a transfer after a pause or a restart.
public struct TransferCheckpoint: Codable, Hashable, Sendable {
    public var finalURL: URL
    public var totalBytes: Int64?
    public var acceptsRanges: Bool
    public var validator: ResourceValidator
    public var segments: [Segment]

    public init(finalURL: URL, totalBytes: Int64?, acceptsRanges: Bool,
                validator: ResourceValidator = .init(), segments: [Segment] = []) {
        self.finalURL = finalURL
        self.totalBytes = totalBytes
        self.acceptsRanges = acceptsRanges
        self.validator = validator
        self.segments = segments
    }

    public var receivedBytes: Int64 { segments.reduce(0) { $0 + $1.received } }
    public var isComplete: Bool { !segments.isEmpty && segments.allSatisfy(\.isComplete) }
}

/// How the browser or the user reached the file. Cookies are never written to disk.
public struct RequestContext: Codable, Hashable, Sendable {
    public var referrer: String?
    public var userAgent: String?
    public var sourcePage: URL?
    /// `Cookie` header value. Kept in memory only: it is left out when encoded.
    public var cookies: String?

    enum CodingKeys: String, CodingKey { case referrer, userAgent, sourcePage }

    public init(referrer: String? = nil, userAgent: String? = nil, sourcePage: URL? = nil, cookies: String? = nil) {
        self.referrer = referrer
        self.userAgent = userAgent
        self.sourcePage = sourcePage
        self.cookies = cookies
    }
}

public enum DownloadFailure: Codable, Hashable, Sendable, Error {
    case loginRefused(realm: String?)
    case notFound
    case forbidden
    case serverError(status: Int)
    /// The server answered, but not in a way a download can use (for example an HTML page instead of the file).
    case unexpectedReply(String)
    case diskFull(needed: Int64, available: Int64)
    case cannotWrite(String)
    case noConnection
    case timedOut
    case hostNotFound
    /// The file on the server is not the one that was started.
    case fileChanged(newSize: Int64?)
    case insecureConnection(String)
    case unsupportedMedia(String)
    case protectedMedia
    case joiningFailed(String)
    case other(String)

    /// Worth trying again without the user doing anything.
    public var isTemporary: Bool {
        switch self {
        case .noConnection, .timedOut, .hostNotFound: true
        case .serverError(let status): status == 408 || status == 429 || (500...599).contains(status)
        default: false
        }
    }
}

public enum DownloadState: Codable, Hashable, Sendable {
    /// Added, but nobody asked for it to start and it is in no running queue.
    case notStarted
    /// In a running queue (or over the "at the same time" limit), waiting for its turn.
    case waiting
    case connecting
    case downloading
    /// All pieces are here; video and audio are being joined.
    case joining
    case paused
    /// Failed for a temporary reason and will try again at `next`.
    case retrying(attempt: Int, of: Int, next: Date, reason: DownloadFailure)
    /// The server no longer accepts the URL.
    case urlExpired
    case failed(DownloadFailure)
    case finished

    public var isActive: Bool {
        switch self {
        case .connecting, .downloading, .joining: true
        default: false
        }
    }
    public var isFinished: Bool { self == .finished }
    /// Counts as "failed" in the status bar. An expired URL needs the user too, but is shown separately.
    public var isFailed: Bool { if case .failed = self { true } else { false } }
}

/// What happens when this one file finishes (board B5, "When finished"). Nil means "as in Settings".
public struct CompletionOptions: Codable, Hashable, Sendable {
    public var showWindow: Bool?
    public var notify: Bool?
    public var playSound: Bool?
    public var openFile: Bool

    public init(showWindow: Bool? = nil, notify: Bool? = nil, playSound: Bool? = nil, openFile: Bool = false) {
        self.showWindow = showWindow
        self.notify = notify
        self.playSound = playSound
        self.openFile = openFile
    }
}

public struct DownloadItem: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var url: URL
    public var fileName: String
    /// Folder the finished file goes to.
    public var folder: URL
    public var categoryID: UUID?
    public var note: String
    public var state: DownloadState
    /// Nil when the server does not say.
    public var totalBytes: Int64?
    /// True when `totalBytes` is only an estimate (streams).
    public var sizeIsEstimate: Bool
    public var receivedBytes: Int64
    /// Nil until the server has been asked.
    public var canResume: Bool?
    public var checkpoint: TransferCheckpoint?
    public var context: RequestContext
    /// Nil means "no queue".
    public var queueID: UUID?
    public var queuePosition: Int
    public var dateAdded: Date
    public var lastTry: Date?
    public var dateFinished: Date?
    /// Seconds spent transferring, over all tries.
    public var activeSeconds: Double
    /// Bytes per second for this download only. Replaces the "each download" limit.
    public var speedLimit: Int64?
    /// When false, `speedLimit` is dropped as soon as the download is paused.
    public var keepsSpeedLimit: Bool
    /// Overrides the number from settings for this file.
    public var connections: Int?
    public var completion: CompletionOptions
    /// Set for streams (HLS or DASH). Nil for ordinary files.
    public var media: MediaPlan?
    /// The site login used, if any. The password itself stays in Keychain.
    public var loginID: UUID?
    /// Where its unfinished data is kept. Nil means the app's own folder; another one is used when that disk is full.
    public var partsFolder: URL?

    public init(id: UUID = UUID(), url: URL, fileName: String, folder: URL, categoryID: UUID? = nil, note: String = "",
                state: DownloadState = .notStarted, totalBytes: Int64? = nil, sizeIsEstimate: Bool = false,
                receivedBytes: Int64 = 0, canResume: Bool? = nil, checkpoint: TransferCheckpoint? = nil,
                context: RequestContext = .init(), queueID: UUID? = nil, queuePosition: Int = 0,
                dateAdded: Date = Date(), lastTry: Date? = nil, dateFinished: Date? = nil, activeSeconds: Double = 0,
                speedLimit: Int64? = nil, keepsSpeedLimit: Bool = true, connections: Int? = nil,
                completion: CompletionOptions = .init(), media: MediaPlan? = nil, loginID: UUID? = nil) {
        self.id = id
        self.url = url
        self.fileName = fileName
        self.folder = folder
        self.categoryID = categoryID
        self.note = note
        self.state = state
        self.totalBytes = totalBytes
        self.sizeIsEstimate = sizeIsEstimate
        self.receivedBytes = receivedBytes
        self.canResume = canResume
        self.checkpoint = checkpoint
        self.context = context
        self.queueID = queueID
        self.queuePosition = queuePosition
        self.dateAdded = dateAdded
        self.lastTry = lastTry
        self.dateFinished = dateFinished
        self.activeSeconds = activeSeconds
        self.speedLimit = speedLimit
        self.keepsSpeedLimit = keepsSpeedLimit
        self.connections = connections
        self.completion = completion
        self.media = media
        self.loginID = loginID
    }

    public var fileURL: URL { folder.appendingPathComponent(fileName) }
    /// 0...1, or nil when the size is unknown.
    public var fraction: Double? {
        if state == .finished { return 1 }
        guard let totalBytes, totalBytes > 0 else { return media?.fraction }
        return min(1, Double(receivedBytes) / Double(totalBytes))
    }
}
