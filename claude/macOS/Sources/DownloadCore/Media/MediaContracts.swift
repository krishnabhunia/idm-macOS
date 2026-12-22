import Foundation

public struct MediaRequest: Sendable {
    public var id: UUID
    public var plan: MediaPlan
    /// Folder for the pieces. Kept while paused, so finished pieces are not fetched twice.
    public var workFolder: URL
    /// Where the joined file goes, without an extension the joiner may still change (see `run`).
    public var output: URL
    public var context: RequestContext
    public var credential: Credential?
    public var proxy: ProxySettings
    public var proxyPassword: String?
    public init(id: UUID, plan: MediaPlan, workFolder: URL, output: URL, context: RequestContext = .init(),
                credential: Credential? = nil, proxy: ProxySettings = .init(), proxyPassword: String? = nil) {
        self.id = id; self.plan = plan; self.workFolder = workFolder; self.output = output; self.context = context
        self.credential = credential; self.proxy = proxy; self.proxyPassword = proxyPassword
    }
}

public enum MediaEvent: Sendable {
    /// Pieces done so far, bytes received, estimated total, and speed.
    case progress(MediaPlan, received: Int64, estimatedTotal: Int64?, bytesPerSecond: Double)
    case joining
}

public protocol MediaFetching: Sendable {
    /// Reads a playlist, a manifest or a direct media URL and lists what can be downloaded. Never throws for protected,
    /// live or unsupported media: that is reported in `FoundMedia.problem`.
    func inspect(_ url: URL, title: String, page: URL?, context: RequestContext) async throws -> FoundMedia
    /// Fetches and joins. Returns the finished file, whose extension may be `ts` when nothing could make an MP4.
    /// Cancelling pauses. Problems are thrown as `DownloadFailure`.
    func run(_ request: MediaRequest, onEvent: @escaping @Sendable (MediaEvent) -> Void) async throws -> URL
}

/// Puts finished pieces into one file.
public protocol MediaJoining: Sendable {
    /// Whether this joiner can make `container` from pieces of type `pieceType` ("ts", "mp4", "webm", "aac").
    func canJoin(pieceType: String, hasSeparateAudio: Bool, container: String) async -> Bool
    /// `video` and `audio` are single files whose pieces are already written one after another.
    func join(video: URL?, audio: URL?, output: URL) async throws
}
