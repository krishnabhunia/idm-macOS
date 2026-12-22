import Foundation
import Synchronization
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import DownloadCore

/// The smallest web server that can test a client: one answer per connection, on this Mac only.
private final class LocalServer: Sendable {
    let port: UInt16
    let requests = Mutex<[String]>([])
    /// Bytes handed to the network so far.
    let sent = Mutex(0)
    /// Keeps connections open after the answer, until the client closes them.
    private let staysOpen: Bool
    private let listener: Int32
    private let answer: @Sendable (_ request: String) -> (head: String, body: Data)

    init(staysOpen: Bool = false, answer: @escaping @Sendable (_ request: String) -> (head: String, body: Data)) throws {
        self.staysOpen = staysOpen
        self.answer = answer
        #if canImport(Darwin)
        listener = socket(AF_INET, SOCK_STREAM, 0)
        #else
        listener = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #endif
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let listener = listener
        let ready = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, length) == 0 && listen(listener, 16) == 0 && getsockname(listener, $0, &length) == 0
            }
        }
        guard ready else { throw POSIXError(.EADDRNOTAVAIL) }
        port = UInt16(bigEndian: address.sin_port)
        Thread.detachNewThread { [self] in
            while case let client = accept(listener, nil, nil), client >= 0 {
                Thread.detachNewThread { [self] in serve(client) }
            }
        }
    }

    func stop() {
        shutdown(listener, Int32(SHUT_RDWR))
        close(listener)
    }
    func url(_ path: String) -> URL { URL(string: "http://127.0.0.1:\(port)\(path)")! }

    private func serve(_ client: Int32) {
        defer { close(client) }
        var request = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while request.range(of: Data("\r\n\r\n".utf8)) == nil {
            let count = recv(client, &buffer, buffer.count, 0)
            guard count > 0 else { return }
            request += buffer[..<count]
        }
        let text = String(decoding: request, as: UTF8.self)
        requests.withLock { $0.append(text) }
        let (head, body) = answer(text)
        let bytes = [UInt8]("HTTP/1.1 \(head)\r\nConnection: close\r\n\r\n".utf8) + body
        #if canImport(Darwin)
        var on: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let flags: Int32 = 0
        #else
        let flags = Int32(MSG_NOSIGNAL)
        #endif
        var position = 0
        while position < bytes.count {
            let count = bytes.withUnsafeBytes { send(client, $0.baseAddress! + position, min(65536, bytes.count - position), flags) }
            guard count > 0 else { return }
            position += count
            sent.withLock { $0 += count }
        }
        if staysOpen { _ = recv(client, &buffer, buffer.count, 0) }
    }
}

@Suite struct HTTPMediaSessionTests {
    private func session(credential: Credential? = nil, loginURL: URL? = nil) -> HTTPMediaSession {
        HTTPMediaSession(proxy: ProxySettings(mode: .none), proxyPassword: nil, credential: credential, loginURL: loginURL)
    }
    private func reader(_ url: URL, credential: Credential? = nil, cookies: String? = nil) -> MediaReader {
        MediaReader(session: session(credential: credential, loginURL: url), context: RequestContext(cookies: cookies), root: url)
    }

    @Test func readsRepliesAndRanges() async throws {
        let server = try LocalServer { request in
            request.contains("Range: bytes=0-65535") || request.contains("range: bytes=0-65535")
                ? ("206 Partial Content\r\nContent-Type: video/mp4\r\nContent-Range: bytes 0-3/900\r\nContent-Length: 4", Data("abcd".utf8))
                : ("200 OK\r\nContent-Length: 3", Data("all".utf8))
        }
        defer { server.stop() }
        let head = try await reader(server.url("/a.mp4")).head(server.url("/a.mp4"))
        #expect(head.size == 900 && head.acceptsRanges && !head.isWhole)
        #expect(head.mimeType == "video/mp4" && head.start == Data("abcd".utf8))
        #expect(try await reader(server.url("/")).document(server.url("/")).data == Data("all".utf8))
    }

    @Test func redirectsDoNotCarryCookiesToAnotherSite() async throws {
        let far = try LocalServer { _ in ("200 OK\r\nContent-Length: 2", Data("hi".utf8)) }
        let farURL = far.url("/far")
        let near = try LocalServer { _ in ("302 Found\r\nLocation: \(farURL)\r\nContent-Length: 0", Data()) }
        defer { far.stop(); near.stop() }
        let (data, final) = try await reader(near.url("/"), cookies: "session=1").document(near.url("/"))
        #expect(data == Data("hi".utf8) && final == farURL)
        #expect(near.requests.withLock { $0[0].contains("session=1") })
        #expect(far.requests.withLock { !$0[0].contains("session=1") })
    }

    @Test func logsInWhenAsked() async throws {
        let server = try LocalServer { request in
            request.contains("Basic \(Data("ann:secret".utf8).base64EncodedString())")
                ? ("200 OK\r\nContent-Length: 2", Data("in".utf8))
                : ("401 Unauthorized\r\nWWW-Authenticate: Basic realm=\"Staff\"\r\nContent-Length: 0", Data())
        }
        defer { server.stop() }
        let url = server.url("/")
        #if canImport(Darwin) // Foundation on Linux shows the refusal first and asks for the login afterwards.
        #expect(try await reader(url, credential: Credential(userName: "ann", password: "secret")).document(url).data == Data("in".utf8))
        #endif
        for credential in [nil, Credential(userName: "ann", password: "wrong")] {
            await #expect(throws: DownloadFailure.loginRefused(realm: nil)) { try await reader(url, credential: credential).document(url) }
        }
    }

    /// Pieces of a stream may be on another port of the same host, where somebody else answers.
    @Test func theLoginIsForOneServerOnly() async throws {
        let refusal = "401 Unauthorized\r\nWWW-Authenticate: Basic realm=\"Staff\"\r\nContent-Length: 0"
        let own = try LocalServer { _ in (refusal, Data()) }
        let other = try LocalServer { _ in (refusal, Data()) }
        defer { own.stop(); other.stop() }
        let session = session(credential: Credential(userName: "ann", password: "secret"), loginURL: own.url("/list.m3u8"))
        for server in [own, other] {
            try? await session.load(URLRequest(url: server.url("/piece"))) { _ in } onData: { _ in }
        }
        #expect(own.requests.withLock { $0.contains { $0.contains("Basic ") } })
        #expect(other.requests.withLock { !$0.isEmpty && !$0.contains { $0.contains("Basic ") } })
    }

    @Test func aConnectionThatBreaksIsNotTheEndOfTheFile() async throws {
        let server = try LocalServer { _ in ("200 OK\r\nContent-Length: 1000", Data(count: 10)) }
        defer { server.stop() }
        await #expect(throws: (any Error).self) { try await reader(server.url("/")).document(server.url("/")) }
    }

    @Test(.timeLimit(.minutes(1))) func aSlowReaderHoldsTheServerBack() async throws {
        let size = 60 << 20
        let server = try LocalServer { _ in ("200 OK\r\nContent-Length: \(size)", Data(count: size)) }
        defer { server.stop() }
        var received = 0
        var ahead = 0
        try await session().load(URLRequest(url: server.url("/"))) { _ in } onData: { data in
            if received == 0 {
                // The server goes on until all buffers are full, then its counter stands still.
                var before = -1
                while case let now = server.sent.withLock({ $0 }), now != before {
                    before = now
                    try await Task.sleep(for: .milliseconds(300))
                }
                ahead = before
            }
            received += data.count
        }
        #expect(received == size)
        #if canImport(Darwin)
        #expect(ahead < size / 2)
        #endif
    }

    @Test(.timeLimit(.minutes(1))) func aSlowDownloadHoldsTheServerBack() async throws {
        let size = 60 << 20
        let server = try LocalServer { _ in ("200 OK\r\nContent-Length: \(size)", Data(count: size)) }
        defer { server.stop() }
        let connection = HTTPConnection(TransferRequest(id: UUID(), url: server.url("/"), partFile: FileManager.default.temporaryDirectory))
        defer { connection.invalidate() }
        _ = try await connection.open(URLRequest(url: server.url("/")))
        var received = 0
        var ahead = -1
        while let data = try await connection.read() {
            while received == 0, case let now = server.sent.withLock({ $0 }), now != ahead {
                ahead = now
                try await Task.sleep(for: .milliseconds(300))
            }
            received += data.count
        }
        #expect(received == size)
        #if canImport(Darwin)
        #expect(ahead < size / 2)
        #endif
    }

    /// Without a content type macOS waits for 512 bytes to guess one, before it hands anything over.
    @Test(.timeLimit(.minutes(1))) func cancellingEndsTheRequest() async throws {
        let server = try LocalServer(staysOpen: true) { _ in ("200 OK\r\nContent-Type: video/mp2t\r\nContent-Length: 1000", Data(count: 10)) }
        defer { server.stop() }
        let (started, signal) = AsyncStream.makeStream(of: Void.self)
        let task = Task {
            try await session().load(URLRequest(url: server.url("/"))) { _ in } onData: { _ in signal.yield() }
        }
        for await _ in started { break }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
