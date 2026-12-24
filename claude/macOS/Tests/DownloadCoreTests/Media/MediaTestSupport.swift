import Foundation
import Synchronization
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import DownloadCore

/// A website in memory.
final class FakeMediaSite: MediaSession {
    struct Request: Sendable { var url: URL; var headers: [String: String] }
    enum Trouble: Sendable {
        case status(Int)
        case error(URLError.Code)
        /// Sends half of the body and then ends as if all was well.
        case half
    }
    struct State {
        var files: [String: Data] = [:]
        var types: [String: String] = [:]
        var extraHeaders: [String: [String: String]] = [:]
        var troubles: [String: [Trouble]] = [:]
        var requests: [Request] = []
        var running = 0
        var mostRunning = 0
        var ignoresRanges = false
        /// Said in place of the real size of the file, by path.
        var wrongLengths: [String: String] = [:]
        var onRequest: (@Sendable (URL) async throws -> Void)?
    }
    let state = Mutex(State())
    let base: URL

    init(_ base: String = "https://media.example.org", files: [String: Data] = [:]) {
        self.base = URL(string: base)!
        state.withLock { $0.files = files }
    }

    func url(_ path: String) -> URL { URL(string: path, relativeTo: base)!.absoluteURL }
    func set(_ path: String, _ text: String, type: String? = nil) {
        state.withLock { $0.files[path] = Data(text.utf8); $0.types[path] = type }
    }
    func add(folder: URL, at path: String) throws {
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            let data = try Data(contentsOf: file)
            state.withLock { $0.files["\(path)/\(file.lastPathComponent)"] = data }
        }
    }
    func count(_ path: String) -> Int { state.withLock { $0.requests.filter { $0.url.path == path }.count } }
    func headers(_ path: String) -> [String: String] { state.withLock { $0.requests.last { $0.url.path == path }?.headers ?? [:] } }

    func load(_ request: URLRequest, onReply: (MediaReply) throws -> Void, onData: (Data) async throws -> Void) async throws {
        let url = request.url!, path = url.path
        let hook = state.withLock { state in
            state.requests.append(Request(url: url, headers: request.allHTTPHeaderFields ?? [:]))
            state.running += 1
            state.mostRunning = max(state.mostRunning, state.running)
            return state.onRequest
        }
        defer { state.withLock { $0.running -= 1 } }
        try await hook?(url)
        await Task.yield()

        let (file, trouble, type, extra, ignoresRanges) = state.withLock { state -> (Data?, Trouble?, String?, [String: String], Bool) in
            let trouble = state.troubles[path]?.isEmpty == false ? state.troubles[path]?.removeFirst() : nil
            return (state.files[path], trouble, state.types[path], state.extraHeaders[path] ?? [:], state.ignoresRanges)
        }
        if case .error(let code) = trouble { throw URLError(code) }
        if case .status(let status) = trouble { return try onReply(MediaReply(url: url, status: status, headers: [:])) }
        guard let file else { return try onReply(MediaReply(url: url, status: 404, headers: [:])) }

        var headers = extra
        headers["Content-Type"] = type
        var body = file
        var status = 200
        if let range = request.value(forHTTPHeaderField: "Range"), !ignoresRanges {
            let ends = range.dropFirst("bytes=".count).split(separator: "-").map { Int($0)! }
            guard ends[0] < file.count else { return try onReply(MediaReply(url: url, status: 416, headers: [:])) }
            let last = min(ends[1], file.count - 1)
            body = file.subdata(in: ends[0]..<last + 1)
            status = 206
            headers["Content-Range"] = "bytes \(ends[0])-\(last)/\(file.count)"
        }
        if extra["Content-Length"] != "none" { headers["Content-Length"] = String(body.count) } else { headers["Content-Length"] = nil }
        if let wrong = state.withLock({ $0.wrongLengths[path] }) {
            if status == 206 { headers["Content-Range"] = "bytes 0-\(body.count - 1)/\(wrong)" } else { headers["Content-Length"] = wrong }
        }
        try onReply(MediaReply(url: url, status: status, headers: headers))
        if case .half = trouble { body = body.prefix(body.count / 2) }
        var rest = body[...]
        while !rest.isEmpty {
            try Task.checkCancellation()
            try await onData(Data(rest.prefix(30_000)))
            rest = rest.dropFirst(30_000)
        }
    }
}

final class CountingLimiter: SpeedLimiting {
    let bytes = Mutex(0)
    func acquire(_ bytes: Int, for id: UUID) async throws { self.bytes.withLock { $0 += bytes } }
    func setTotal(_ bytesPerSecond: Int64?) async {}
    func setLimit(_ bytesPerSecond: Int64?, for id: UUID) async {}
}

/// "Joins" by writing the inputs one after another.
final class FakeJoiner: MediaJoining {
    let types: Set<String>
    let failure: DownloadFailure?
    let joined = Mutex<[String]>([])
    init(_ types: Set<String>, failure: DownloadFailure? = nil) { self.types = types; self.failure = failure }

    func canJoin(pieceType: String, hasSeparateAudio: Bool, container: String) async -> Bool { types.contains(pieceType) }
    func join(video: URL?, audio: URL?, output: URL) async throws {
        joined.withLock { $0.append([video, audio].compactMap { $0?.lastPathComponent }.joined(separator: "+")) }
        if let failure { throw failure }
        var data = Data()
        for file in [video, audio].compactMap({ $0 }) { data += try Data(contentsOf: file) }
        try data.write(to: output, options: .withoutOverwriting)
    }
}

final class MediaEvents: Sendable {
    private let all = Mutex<[MediaEvent]>([])
    var handler: @Sendable (MediaEvent) -> Void { { event in self.all.withLock { $0.append(event) } } }
    var plans: [MediaPlan] { all.withLock { $0.compactMap { if case .progress(let plan, _, _, _) = $0 { plan } else { nil } } } }
    var received: [Int64] { all.withLock { $0.compactMap { if case .progress(_, let bytes, _, _) = $0 { bytes } else { nil } } } }
    var totals: [Int64?] { all.withLock { $0.compactMap { if case .progress(_, _, let total, _) = $0 { .some(total) } else { nil } } } }
}

/// A folder that is deleted with its owner.
final class MediaTestFolder: Sendable {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("media-\(UUID().uuidString)")
    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }
    var work: URL { url.appendingPathComponent("work") }
    func file(_ name: String) -> URL { url.appendingPathComponent(name) }
    var workNames: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: work.path)) ?? []).sorted() }
}

extension MediaFetcher {
    init(site: FakeMediaSite, joiners: [any MediaJoining] = [], limiter: any SpeedLimiting = CountingLimiter()) {
        self.init(limiter: limiter, joiners: joiners, retryDelay: { _ in .zero }) { _, _, _, _ in site }
    }
}

func mediaRequest(_ source: MediaSource, container: String, in folder: MediaTestFolder, name: String = "Lecture 1.5",
                  context: RequestContext = .init()) -> MediaRequest {
    MediaRequest(id: UUID(), plan: MediaPlan(source: source, container: container), workFolder: folder.work,
                 output: folder.file(name), context: context)
}
