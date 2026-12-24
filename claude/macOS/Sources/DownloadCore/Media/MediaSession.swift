import Foundation
import Synchronization
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Fetches single addresses. Tests replace it.
protocol MediaSession: Sendable {
    /// Calls `onReply` once, then `onData` for each part of the body. The next part is read only after `onData` returns.
    /// Throwing from either stops the request.
    func load(_ request: URLRequest, onReply: (MediaReply) throws -> Void, onData: (Data) async throws -> Void) async throws
}

struct MediaReply: Sendable {
    /// After redirects.
    var url: URL
    var status: Int
    /// Names in lowercase.
    var headers: [String: String]

    init(url: URL, status: Int, headers: [String: String]) {
        self.url = url
        self.status = status
        self.headers = Dictionary(headers.map { ($0.lowercased(), $1) }) { first, _ in first }
    }

    var mimeType: String {
        (headers["content-type"] ?? "").prefix { $0 != ";" }.trimmingCharacters(in: .whitespaces).lowercased()
    }
    /// Length of this body, when it arrives as stored.
    var length: Int64? {
        guard (headers["content-encoding"] ?? "identity").lowercased() == "identity" else { return nil }
        return headers["content-length"].flatMap { Int64(bytes: $0) }
    }
    /// From `Content-Range: bytes 0-99/1234`.
    var range: (first: Int64, total: Int64?)? {
        guard let text = headers["content-range"], text.lowercased().hasPrefix("bytes ") else { return nil }
        let parts = text.dropFirst(6).split(separator: "/")
        guard let first = parts.first?.split(separator: "-").first.flatMap({ Int64(bytes: $0) }) else { return nil }
        return (first, parts.count > 1 ? Int64(bytes: parts[1]) : nil)
    }
}

/// The real one. The login is offered only to the server of `loginURL`.
final class HTTPMediaSession: MediaSession {
    private let session: URLSession
    private let router: ReplyRouter

    init(proxy: ProxySettings, proxyPassword: String?, credential: Credential?, loginURL: URL?) {
        router = ReplyRouter(credential: credential, loginURL: loginURL)
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.underlyingQueue = router.queue
        session = URLSession(configuration: HTTPSupport.configuration(proxy: proxy, proxyPassword: proxyPassword),
                             delegate: router, delegateQueue: queue)
    }

    deinit { session.invalidateAndCancel() }

    func load(_ request: URLRequest, onReply: (MediaReply) throws -> Void, onData: (Data) async throws -> Void) async throws {
        let receiver = Receiver(session.dataTask(with: request))
        router.add(receiver)
        defer { receiver.stop(CancellationError()) }
        try await withTaskCancellationHandler {
            receiver.task.resume()
            while let event = try await receiver.next() {
                switch event {
                case .reply(let reply): try onReply(reply)
                case .data(let data): try await onData(data)
                }
            }
        } onCancel: {
            receiver.stop(CancellationError())
        }
    }
}

/// Hands the events of one request over to the task that reads them, and holds the server back when they pile up.
private final class Receiver: Sendable {
    enum Event: Sendable { case reply(MediaReply), data(Data) }
    private struct State {
        var events: [Event] = []
        var buffered = 0
        var isFull = false
        var end: Result<Void, any Error>?
        var reader: CheckedContinuation<Event?, any Error>?
    }
    private static let most = 1 << 20

    let task: URLSessionDataTask
    private let state = Mutex(State())
    /// Signalled when a full buffer has room again, or the request has ended.
    private let room = DispatchSemaphore(value: 0)

    init(_ task: URLSessionDataTask) { self.task = task }

    /// Returns only when there is room for more. Suspending the task does not help: macOS goes on receiving.
    func add(_ event: Event) {
        let (reader, isFull) = state.withLock { state -> (CheckedContinuation<Event?, any Error>?, Bool) in
            guard state.end == nil else { return (nil, false) }
            if let reader = state.reader { state.reader = nil; return (reader, false) }
            state.events.append(event)
            if case .data(let data) = event { state.buffered += data.count }
            state.isFull = state.buffered > Self.most
            return (nil, state.isFull)
        }
        reader?.resume(returning: event)
        if isFull { room.wait() }
    }

    private func makeRoom(_ state: inout State) {
        guard state.isFull else { return }
        state.isFull = false
        room.signal()
    }

    /// The first call counts. Events that already arrived can still be read after a normal end.
    func finish(_ result: Result<Void, any Error>) {
        let reader = state.withLock { state -> CheckedContinuation<Event?, any Error>? in
            if state.end == nil { state.end = result }
            makeRoom(&state)
            defer { state.reader = nil }
            return state.reader
        }
        reader?.resume(with: result.map { nil })
    }

    func stop(_ error: any Error) {
        finish(.failure(error))
        task.cancel()
    }

    /// Nil at the end of the body.
    func next() async throws -> Event? {
        try await withCheckedThrowingContinuation { continuation in
            let answer = state.withLock { state -> Result<Event?, any Error>? in
                if case .failure(let error)? = state.end { return .failure(error) }
                guard !state.events.isEmpty else {
                    if state.end != nil { return .success(nil) }
                    state.reader = continuation
                    return nil
                }
                let event = state.events.removeFirst()
                if case .data(let data) = event { state.buffered -= data.count }
                if state.buffered < Self.most / 4 { makeRoom(&state) }
                return .success(event)
            }
            if let answer { continuation.resume(with: answer) }
        }
    }
}

private final class ReplyRouter: NSObject, URLSessionDataDelegate, Sendable {
    /// A queue of its own, because it may have to wait for the reader. Kept here, because an operation queue does not own it
    /// and the session keeps its delegate until the last callback.
    let queue = DispatchQueue(label: "HTTPMediaSession")
    private let receivers = Mutex<[Int: Receiver]>([:])
    private let credential: Credential?
    private let loginURL: URL?

    init(credential: Credential?, loginURL: URL?) {
        self.credential = credential
        self.loginURL = loginURL
    }

    func add(_ receiver: Receiver) { receivers.withLock { $0[receiver.task.taskIdentifier] = receiver } }
    private func receiver(_ task: URLSessionTask) -> Receiver? { receivers.withLock { $0[task.taskIdentifier] } }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse, let url = http.url {
            var headers: [String: String] = [:]
            for (name, value) in http.allHeaderFields { headers["\(name)"] = "\(value)" }
            receiver(dataTask)?.add(.reply(MediaReply(url: url, status: http.statusCode, headers: headers)))
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        receiver(dataTask)?.add(.data(data))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        receivers.withLock { $0.removeValue(forKey: task.taskIdentifier) }?.finish(error.map { .failure($0) } ?? .success(()))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(HTTPSupport.redirect(request, from: response.url))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        let methods = [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest]
        guard let credential, let loginURL, methods.contains(space.authenticationMethod), !space.isProxy(),
              HTTPSupport.isLoginServer(space.host, port: space.port, for: loginURL), challenge.previousFailureCount == 0 else {
            return completionHandler(.performDefaultHandling, nil)
        }
        completionHandler(.useCredential, URLCredential(user: credential.userName, password: credential.password, persistence: .none))
    }
}
