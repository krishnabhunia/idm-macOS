import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum Validator: Codable, Equatable, Sendable {
    case etag(String)
    case modified(String)

    /// If-Range requires a strong validator. A weak ETag must not be used,
    /// including via a Last-Modified fallback. Allow a date only when it
    /// meets the conservative HTTP 60-second rule (RFC 7232 section 2.2.2).
    init?(_ response: HTTPURLResponse) {
        if let value = response.value(forHTTPHeaderField: "ETag") {
            let bytes = value.utf8
            guard bytes.count >= 2, bytes.first == 34, bytes.last == 34,
                  bytes.dropFirst().dropLast().allSatisfy({ $0 == 33 || (35...126).contains($0) })
            else { return nil }
            self = .etag(value)
        } else {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
            guard let value = response.value(forHTTPHeaderField: "Last-Modified"),
                  let serverDate = response.value(forHTTPHeaderField: "Date"),
                  let modified = formatter.date(from: value), let now = formatter.date(from: serverDate),
                  now.timeIntervalSince(modified) >= 60 else { return nil }
            self = .modified(value)
        }
    }

    var value: String {
        switch self {
        case .etag(let value), .modified(let value): return value
        }
    }
}

private extension HTTPURLResponse {
    var range: (start: Int64, end: Int64, length: Int64)? {
        guard let field = value(forHTTPHeaderField: "Content-Range")?.lowercased(),
              field.hasPrefix("bytes ") else { return nil }
        let halves = field.dropFirst(6).split(separator: "/", omittingEmptySubsequences: false)
        guard halves.count == 2, let length = Int64(halves[1]) else { return nil }
        let bounds = halves[0].split(separator: "-", omittingEmptySubsequences: false)
        guard bounds.count == 2, let start = Int64(bounds[0]), let end = Int64(bounds[1]),
              start >= 0, start <= end, end < length else { return nil }
        return (start, end, length)
    }
}

enum RequestKind: Sendable {
    case probe
    case whole
    case range(Plan, Part)

    func apply(to request: inout URLRequest) {
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue(nil, forHTTPHeaderField: "Range")
        request.setValue(nil, forHTTPHeaderField: "If-Range")
        switch self {
        case .probe: request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        case .whole: break
        case .range(let plan, let part):
            guard let size = part.length else { return }
            let first = part.offset + part.written
            let last = part.offset + size - 1
            request.setValue("bytes=\(first)-\(last)", forHTTPHeaderField: "Range")
            request.setValue(plan.validator?.value, forHTTPHeaderField: "If-Range")
        }
    }

    /// Nil means the probe is complete. A 200 from the probe is already a full
    /// body, so use that response directly rather than request a second copy.
    func destination(for response: HTTPURLResponse, attempt: Attempt) throws -> Part? {
        guard let url = response.url, url.isDownloadURL else { throw TransferError.invalidResponse }
        let status = response.statusCode
        if case .probe = self, [400, 405, 416].contains(status) { return nil }
        if [403, 404, 410].contains(status) { throw TransferError.expired(status) }
        guard status == 200 || status == 206 else { throw TransferError.httpStatus(status) }
        if let encoding = response.value(forHTTPHeaderField: "Content-Encoding"),
           encoding.lowercased() != "identity" { throw TransferError.invalidResponse }

        switch self {
        case .probe where status == 206:
            if let range = response.range, range.start == 0, range.end == 0,
               let validator = Validator(response) {
                try attempt.prepare(url: url, length: range.length, validator: validator)
            }
            return nil
        case .probe, .whole:
            guard status == 200, response.value(forHTTPHeaderField: "Content-Range") == nil else {
                throw TransferError.invalidResponse
            }
            let size = response.expectedContentLength
            try attempt.prepare(url: url, length: size >= 0 ? size : nil, validator: nil)
            return attempt.parts.first
        case .range(let plan, let part):
            guard status == 206, let range = response.range, let size = part.length,
                  range.start == part.offset + part.written, range.end == part.offset + size - 1,
                  range.length == plan.length, plan.matches(url), Validator(response) == plan.validator,
                  response.expectedContentLength < 0 || response.expectedContentLength == size - part.written
            else { throw TransferError.sourceChanged }
            return part
        }
    }
}

// The first eligible challenge performs the Keychain lookup on the session's
// delegate queue. All segments of this attempt share its result, including nil.
final class ChallengeCredential: @unchecked Sendable {
    private let lock = NSLock()
    private var lookup: (@Sendable () -> URLCredential?)?
    private var value: URLCredential?

    init(_ lookup: @escaping @Sendable () -> URLCredential?) { self.lookup = lookup }

    func read() -> URLCredential? {
        lock.lock()
        defer { lock.unlock() }
        if let lookup {
            value = lookup()
            self.lookup = nil
        }
        return value
    }
}

struct HTTPClient: @unchecked Sendable {
    let request: URLRequest
    let credential: ChallengeCredential
    let control: TransferControl

    func fetch(_ kind: RequestKind, attempt: Attempt) async throws {
        try Task.checkCancellation()
        try control.check()
        var outgoing = request
        kind.apply(to: &outgoing)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let delegate = Stream(client: self, kind: kind, attempt: attempt)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: outgoing)
        defer { control.unregister(task) }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.completion = continuation
                do {
                    try control.register(task)
                    task.resume()
                } catch {
                    delegate.completion = nil
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            control.cancel()
        }
        try control.check()
        try Task.checkCancellation()
    }
}

/// A serial URLSession delegate queue owns one response and one part. Only
/// validated bytes reach disk. No entire file is buffered in process memory.
private final class Stream: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let client: HTTPClient
    let kind: RequestKind
    let attempt: Attempt
    var completion: CheckedContinuation<Void, Error>?
    private var part: Part?
    private var failure: Error?
    private var probeComplete = false
    private var redirects = 0

    init(client: HTTPClient, kind: RequestKind, attempt: Attempt) {
        self.client = client
        self.kind = kind
        self.attempt = attempt
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        redirects += 1
        guard redirects <= 10, let target = request.url, target.isDownloadURL,
              let source = response.url,
              !(source.scheme?.lowercased() == "https" && target.scheme?.lowercased() != "https")
        else {
            failure = TransferError.invalidRequest
            completionHandler(nil)
            return
        }
        // Rebuild cross-origin requests from scratch. In particular, do not
        // forward Authorization, cookies, or custom secrets with a redirect.
        let sameOrigin = source.sameOrigin(as: target) && client.request.url?.sameOrigin(as: target) == true
        var redirected = sameOrigin ? request : URLRequest(url: target)
        kind.apply(to: &redirected)
        completionHandler(redirected)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodHTTPBasic else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        guard !space.isProxy(), challenge.previousFailureCount == 0, let origin = client.request.url,
              origin.scheme?.lowercased() == "https", space.protocol?.lowercased() == "https",
              space.host.lowercased() == origin.host?.lowercased(), space.port == (origin.port ?? 443),
              task.currentRequest?.url?.sameOrigin(as: origin) == true,
              let login = client.credential.read(), let user = login.user, let password = login.password else {
            failure = TransferError.httpStatus(space.isProxy() ? 407 : 401)
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(user: user, password: password, persistence: .none))
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        do {
            try client.control.check()
            guard let http = response as? HTTPURLResponse else { throw TransferError.invalidResponse }
            part = try kind.destination(for: http, attempt: attempt)
            probeComplete = part == nil
            completionHandler(probeComplete ? .cancel : .allow)
        } catch {
            failure = error
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil, let part else { return }
        let throttle = client.control.limited
        if throttle { dataTask.suspend() }
        defer { if throttle { dataTask.resume() } }
        do {
            var remaining = data
            while !remaining.isEmpty {
                let count = try client.control.allowance(remaining.count)
                try part.append(remaining.prefix(count))
                remaining = remaining.dropFirst(count)
                attempt.meter.record(part)
            }
        } catch {
            failure = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        do {
            try client.control.check()
            if let failure { throw failure }
            if !probeComplete {
                if let error { throw error }
                guard let part, part.length == nil || part.isComplete else { throw TransferError.incomplete }
                try part.handle.synchronize()
                attempt.meter.record(part, complete: true)
            }
            completion?.resume()
        } catch {
            completion?.resume(throwing: error)
        }
        completion = nil
    }
}
