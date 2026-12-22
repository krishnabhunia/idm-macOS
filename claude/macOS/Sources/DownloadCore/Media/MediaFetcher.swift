import Foundation

/// Downloads video and audio from ordinary files, HLS and DASH.
public struct MediaFetcher: MediaFetching {
    typealias SessionMaker = @Sendable (ProxySettings, String?, Credential?, _ loginHost: String?) -> any MediaSession

    private let limiter: any SpeedLimiting
    private let joining: MediaJoiners
    private let proxy: @Sendable () async -> (ProxySettings, String?)
    private let retryDelay: @Sendable (Int) -> Duration
    private let makeSession: SessionMaker

    /// `joiners` are tried in order. `proxy` returns the current proxy and its password; `inspect` asks for it, because
    /// only `run` is given one.
    public init(limiter: any SpeedLimiting, joiners: [any MediaJoining],
                proxy: @escaping @Sendable () async -> (ProxySettings, String?) = { (ProxySettings(), nil) }) {
        self.init(limiter: limiter, joiners: joiners, proxy: proxy, retryDelay: { .seconds(1 << ($0 - 1)) }) {
            HTTPMediaSession(proxy: $0, proxyPassword: $1, credential: $2, loginHost: $3)
        }
    }

    init(limiter: any SpeedLimiting, joiners: [any MediaJoining],
         proxy: @escaping @Sendable () async -> (ProxySettings, String?) = { (ProxySettings(), nil) },
         retryDelay: @escaping @Sendable (Int) -> Duration, makeSession: @escaping SessionMaker) {
        self.limiter = limiter
        self.joining = MediaJoiners(joiners: joiners)
        self.proxy = proxy
        self.retryDelay = retryDelay
        self.makeSession = makeSession
    }

    public func inspect(_ url: URL, title: String, page: URL?, context: RequestContext) async throws -> FoundMedia {
        guard url.isWeb else { return FoundMedia(title: title, page: page, context: context, problem: .unsupported) }
        let (proxy, password) = await proxy()
        let reader = MediaReader(session: makeSession(proxy, password, nil, nil), context: context, root: url)
        var inspector = MediaInspector(reader: reader, joining: joining,
                                       found: FoundMedia(title: title, page: page, context: context))
        do {
            try await inspector.inspect(url)
        } catch let problem as MediaProblem {
            inspector.found.variants = []
            inspector.found.problem = problem
        } catch {
            throw MediaRun.reported(error)
        }
        return inspector.found
    }

    public func run(_ request: MediaRequest, onEvent: @escaping @Sendable (MediaEvent) -> Void) async throws -> URL {
        guard let root = request.plan.source.root else { throw DownloadFailure.unsupportedMedia("There is nothing to download.") }
        let session = makeSession(request.proxy, request.proxyPassword, request.credential, root.host)
        let run = MediaRun(request: request, reader: MediaReader(session: session, context: request.context, root: root),
                           limiter: limiter, joining: joining, retryDelay: retryDelay, onEvent: onEvent)
        do { return try await run.run() } catch { throw MediaRun.reported(error) }
    }
}

extension MediaSource {
    /// The address the stream was started from. Cookies and logins belong to its site.
    var root: URL? {
        switch self {
        case .file(let url), .dash(let url, _, _): url
        case .hls(let video, let audio): video ?? audio
        }
    }
}

/// Picks who can make a file.
struct MediaJoiners: Sendable {
    let joiners: [any MediaJoining]

    func able(_ types: [String], container: String) async -> [any MediaJoining] {
        var result: [any MediaJoining] = []
        let type = Self.hardest(types)
        for joiner in joiners where await joiner.canJoin(pieceType: type, hasSeparateAudio: types.count > 1, container: container) {
            result.append(joiner)
        }
        return result
    }

    /// With two kinds of pieces, a joiner has to cope with the less common one.
    static func hardest(_ types: [String]) -> String {
        let order = ["mp4", "mp3", "aac", "ts", "webm"]
        return types.max { (order.firstIndex(of: $0) ?? order.count) < (order.firstIndex(of: $1) ?? order.count) } ?? "mp4"
    }

    func videoContainer(_ video: String, separateAudio audio: String?) async -> String {
        if let audio { return video == "webm" && audio == "webm" ? "webm" : "mp4" }
        if video == "ts", !(await able(["ts"], container: "mp4").isEmpty) { return "mp4" }
        return video
    }

    func audioContainer(_ audio: String) async -> String {
        if audio == "mp4" { return "m4a" }
        if ["ts", "aac"].contains(audio), !(await able([audio], container: "m4a").isEmpty) { return "m4a" }
        return audio
    }
}
