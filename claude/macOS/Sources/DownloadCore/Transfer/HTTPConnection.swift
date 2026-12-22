import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One connection to a server, used for one request after another.
///
/// It has a `URLSession` of its own, because requests in one session may share a single HTTP/2 connection.
/// The body is handed over piece by piece. When the reader is slower than the network, the task is suspended,
/// so data does not pile up in memory.
///
/// `@unchecked Sendable`: `state` is guarded by `lock`, everything else is constant.
final class HTTPConnection: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private struct State {
        var task: URLSessionDataTask?
        var head: CheckedContinuation<HTTPURLResponse, any Error>?
        var reader: CheckedContinuation<Data?, any Error>?
        var buffer: [Data] = []
        var buffered = 0
        var isSuspended = false
        var end: Result<Void, any Error>?
        var hasSentLogin = false
    }

    private static let pauseAbove = 512 * 1024
    private static let resumeBelow = 128 * 1024

    private let credential: Credential?
    private let loginURL: URL
    private let lock = NSLock()
    private var state = State()
    private var session: URLSession!

    /// `credential` is only ever sent to the server of `request.url`.
    init(_ request: TransferRequest) {
        credential = request.credential
        loginURL = request.url
        super.init()
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        session = URLSession(configuration: HTTPSupport.configuration(proxy: request.proxy, proxyPassword: request.proxyPassword),
                             delegate: self, delegateQueue: queue)
    }

    /// Sends a request and returns the final answer, after redirects and logins. Ends the request before it, if any.
    func open(_ request: URLRequest) async throws -> HTTPURLResponse {
        close()
        let task = session.dataTask(with: request)
        lock.withLock { state = State(task: task) }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let end = lock.withLock {
                    if state.end == nil { state.head = continuation }
                    return state.end
                }
                if case .failure(let error) = end { continuation.resume(throwing: error) } else { task.resume() }
            }
        } onCancel: {
            close()
        }
    }

    /// The next piece of the body, or nil at its end.
    func read() async throws -> Data? {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock {
                    if !state.buffer.isEmpty {
                        let data = state.buffer.removeFirst()
                        state.buffered -= data.count
                        if state.isSuspended, state.buffered < Self.resumeBelow {
                            state.isSuspended = false
                            state.task?.resume()
                        }
                        continuation.resume(returning: data)
                    } else if let end = state.end {
                        continuation.resume(with: end.map { nil })
                    } else {
                        state.reader = continuation
                    }
                }
            }
        } onCancel: {
            close()
        }
    }

    /// Ends the current request. A waiting `open` or `read` throws `CancellationError`.
    func close() {
        lock.withLock {
            guard state.task != nil, state.end == nil else { return }
            state.task?.cancel()
            finish(.failure(CancellationError()))
        }
    }

    /// Must be called once at the end: a session keeps its delegate alive until then.
    func invalidate() {
        close()
        session.invalidateAndCancel()
    }

    /// Call with `lock` held.
    private func finish(_ result: Result<Void, any Error>) {
        guard state.end == nil else { return }
        state.end = result
        state.head?.resume(with: result.flatMap { .failure(DownloadFailure.unexpectedReply("The server sent no answer.")) })
        state.head = nil
        state.reader?.resume(with: result.map { nil })
        state.reader = nil
    }

    // MARK: URLSessionDataDelegate

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        let isWanted = lock.withLock {
            guard dataTask === state.task, state.end == nil, let response = response as? HTTPURLResponse else { return false }
            #if canImport(FoundationNetworking)
            // Foundation on Linux also reports the 401 it is about to answer with the login.
            if response.statusCode == 401, credential != nil, !state.hasSentLogin,
               let url = response.url, isLoginServer(url.host, port: url.effectivePort) {
                state.hasSentLogin = true
                return true
            }
            #endif
            state.head?.resume(returning: response)
            state.head = nil
            return true
        }
        completionHandler(isWanted ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.withLock {
            // Without `head == nil`, the body of a hidden 401 would end up in the file (Linux only).
            guard dataTask === state.task, state.end == nil, state.head == nil else { return }
            if let reader = state.reader {
                state.reader = nil
                reader.resume(returning: data)
                return
            }
            state.buffer.append(data)
            state.buffered += data.count
            #if canImport(Darwin)
            // Not on Linux: Foundation there crashes when a task is suspended and soon resumed.
            if !state.isSuspended, state.buffered > Self.pauseAbove {
                state.isSuspended = true
                dataTask.suspend()
            }
            #endif
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        lock.withLock {
            guard task === state.task else { return }
            finish(error.map { .failure($0) } ?? .success(()))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(HTTPSupport.redirect(request, from: response.url))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        switch space.authenticationMethod {
        case NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest, NSURLAuthenticationMethodNTLM:
            guard !space.isProxy() else { return completionHandler(.performDefaultHandling, nil) }
            if let credential, challenge.previousFailureCount == 0, isLoginServer(space.host, port: space.port) {
                completionHandler(.useCredential, URLCredential(user: credential.userName, password: credential.password, persistence: .forSession))
            } else {
                // Lets the 401 through, which becomes `.loginRefused`.
                completionHandler(.performDefaultHandling, nil)
            }
        case NSURLAuthenticationMethodNegotiate:
            // Needs Kerberos. Refusing it makes the system try the next method the server offers.
            completionHandler(.rejectProtectionSpace, nil)
        default:
            completionHandler(.performDefaultHandling, nil)
        }
    }

    /// A server that moves its own address from HTTP to HTTPS is still the same server.
    private func isLoginServer(_ host: String?, port: Int) -> Bool {
        guard host?.lowercased() == loginURL.host?.lowercased() else { return false }
        return port == loginURL.effectivePort || (loginURL.effectivePort == 80 && port == 443)
    }
}

private extension URL {
    var effectivePort: Int { port ?? (scheme?.lowercased() == "https" ? 443 : 80) }
}
