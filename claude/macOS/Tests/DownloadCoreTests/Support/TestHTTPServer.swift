import Foundation

/// A small HTTP/1.1 server on 127.0.0.1 whose answers are scripted per path.
///
/// `@unchecked Sendable`: every mutable property is guarded by `lock`.
final class TestHTTPServer: @unchecked Sendable {
    struct Request: Sendable {
        var method: String
        /// With the query, as sent.
        var target: String
        var headers: [String: String]
        var path: String { String(target.prefix { $0 != "?" }) }
        /// Header names are matched in lowercase.
        subscript(name: String) -> String? { headers[name.lowercased()] }
        /// First byte asked for, or nil without a `Range` header.
        var rangeStart: Int? {
            self["range"].flatMap { Int($0.dropFirst("bytes=".count).prefix { $0 != "-" }) }
        }
    }

    struct Login: Sendable {
        var user: String
        var password: String
        var realm = "Files"
    }

    struct Resource: Sendable {
        var body: Data
        var acceptsRanges = true
        /// Sends the part that was asked for even when `If-Range` names another version.
        var ignoresIfRange = false
        var contentType: String? = "application/octet-stream"
        var etag: String?
        var lastModified: String?
        /// Raw header value. Written to the wire as `dispositionEncoding`.
        var disposition: String?
        var dispositionEncoding = String.Encoding.utf8
        var extraHeaders: [String: String] = [:]
        /// False sends the body without `Content-Length` and closes the connection at the end.
        var sendsLength = true
        /// Replaces the correct `Content-Range` of a 206.
        var contentRange: String?
        /// Sends at most this many bytes of a range.
        var longestPart: Int?
        /// Says `*` in place of the size of the whole file.
        var hidesTotal = false
        /// Status codes for the next requests, one each. 0 means a normal answer.
        var statuses: [Int] = []
        /// Returns a status to refuse a request with, or nil to answer it.
        var refuse: (@Sendable (Request) -> Int?)?
        /// For the next answers, one each: close the connection after this many body bytes. A negative number means "do not".
        var drops: [Int] = []
        /// For each connection.
        var bytesPerSecond: Int?
        /// Another speed for answers that begin at this offset.
        var slowStart: (offset: Int, bytesPerSecond: Int)?
        var redirect: URL?
        var login: Login?
        var maxConnections: Int?
        /// Sent to connections over `maxConnections`.
        var busyStatus = 503

        init(_ body: Data) { self.body = body }
    }

    let port: UInt16
    private let listener: Int32
    private let lock = NSLock()
    private var resources: [String: Resource] = [:]
    private var log: [Request] = []
    private var clients: Set<Int32> = []
    private var active: [String: Int] = [:]
    private var peak: [String: Int] = [:]
    private var isStopped = false

    init() throws {
        #if os(Linux)
        listener = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #else
        listener = socket(AF_INET, SOCK_STREAM, 0)
        #endif
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let listener = listener
        let isReady = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, size) == 0 && listen(listener, 64) == 0 && getsockname(listener, $0, &size) == 0
            }
        }
        guard isReady else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        port = UInt16(bigEndian: address.sin_port)
        Thread.detachNewThread { [self] in acceptConnections() }
    }

    func url(_ path: String) -> URL { URL(string: "http://127.0.0.1:\(port)\(path)")! }

    subscript(path: String) -> Resource? {
        get { lock.withLock { resources[path] } }
        set { lock.withLock { resources[path] = newValue } }
    }

    var requests: [Request] { lock.withLock { log } }
    func requests(for path: String) -> [Request] { requests.filter { $0.path == path } }
    /// The most requests for `path` that were being answered at the same moment.
    func mostConnections(for path: String) -> Int { lock.withLock { peak[path] ?? 0 } }

    func stop() {
        lock.withLock {
            guard !isStopped else { return }
            isStopped = true
            for client in clients { shutdown(client, Int32(SHUT_RDWR)) }
        }
    }

    // MARK: Connections

    private func acceptConnections() {
        defer { close(listener) }
        while !lock.withLock({ isStopped }) {
            var waiting = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
            guard poll(&waiting, 1, 50) > 0 else { continue }
            let client = accept(listener, nil, nil)
            guard client >= 0 else { continue }
            #if !os(Linux)
            var on: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            #endif
            _ = lock.withLock { clients.insert(client) }
            Thread.detachNewThread { [self] in
                while let request = readRequest(from: client), answer(request, to: client) {}
                lock.withLock {
                    clients.remove(client)
                    close(client)
                }
            }
        }
    }

    private func readRequest(from client: Int32) -> Request? {
        var head: [UInt8] = []
        var byte: UInt8 = 0
        while !head.suffix(4).elementsEqual([13, 10, 13, 10]) {
            guard recv(client, &byte, 1, 0) == 1 else { return nil }
            head.append(byte)
        }
        let lines = String(decoding: head, as: UTF8.self).components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count == 3 else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return Request(method: String(first[0]), target: String(first[1]), headers: headers)
    }

    /// Returns false when the connection must be closed.
    private func answer(_ request: Request, to client: Int32) -> Bool {
        let path = request.path
        lock.lock()
        log.append(request)
        guard var resource = resources[path] else {
            lock.unlock()
            return reply(status: 404, headers: [:], body: Data("Not here".utf8), to: client)
        }
        let status = resource.statuses.isEmpty ? 0 : resource.statuses.removeFirst()
        let running = active[path, default: 0]
        let isBusy = resource.maxConnections.map { running >= $0 } ?? false
        let refusal = status != 0 ? status : isBusy ? resource.busyStatus : resource.refuse?(request)
        let isLoggedIn = resource.login.map {
            request["authorization"] == "Basic " + Data("\($0.user):\($0.password)".utf8).base64EncodedString()
        } ?? true
        var drop = -1
        if refusal == nil, isLoggedIn, resource.redirect == nil, !resource.drops.isEmpty { drop = resource.drops.removeFirst() }
        resources[path] = resource
        active[path] = running + 1
        peak[path] = max(peak[path] ?? 0, running + 1)
        lock.unlock()
        defer { lock.withLock { active[path]! -= 1 } }

        if let refusal { return reply(status: refusal, headers: [:], body: Data("Refused".utf8), to: client) }
        if let login = resource.login, !isLoggedIn {
            return reply(status: 401, headers: ["WWW-Authenticate": "Basic realm=\"\(login.realm)\""], body: Data("Log in".utf8), to: client)
        }
        if let target = resource.redirect {
            return reply(status: 302, headers: ["Location": target.absoluteString], body: Data(), to: client)
        }
        return sendFile(resource, for: request, drop: drop, to: client)
    }

    private func sendFile(_ resource: Resource, for request: Request, drop: Int, to client: Int32) -> Bool {
        let total = resource.body.count
        var headers = resource.extraHeaders
        headers["Content-Type"] = resource.contentType
        headers["ETag"] = resource.etag
        headers["Last-Modified"] = resource.lastModified
        headers["Content-Disposition"] = resource.disposition
        var resource = resource
        if let slow = resource.slowStart, slow.offset == request.rangeStart ?? 0 { resource.bytesPerSecond = slow.bytesPerSecond }
        let isUnchanged = resource.ignoresIfRange || request["if-range"].map { $0 == resource.etag || $0 == resource.lastModified } ?? true
        guard resource.acceptsRanges, isUnchanged, let start = request.rangeStart else {
            return reply(status: 200, headers: headers, body: resource.body, to: client, options: resource, drop: drop)
        }
        guard start < total else {
            headers["Content-Range"] = resource.contentRange ?? "bytes */\(total)"
            return reply(status: 416, headers: headers, body: Data(), to: client, options: resource)
        }
        let last = request["range"].flatMap { Int($0.split(separator: "-", omittingEmptySubsequences: false).last ?? "") } ?? total
        let end = min(last, total - 1, resource.longestPart.map { start + $0 - 1 } ?? .max)
        headers["Content-Range"] = resource.contentRange ?? "bytes \(start)-\(end)/\(resource.hidesTotal ? "*" : "\(total)")"
        return reply(status: 206, headers: headers, body: resource.body[(resource.body.startIndex + start)...(resource.body.startIndex + end)],
                     to: client, options: resource, drop: drop)
    }

    private func reply(status: Int, headers: [String: String], body: Data, to client: Int32,
                       options: Resource = Resource(Data()), drop: Int = -1) -> Bool {
        var head = Data("HTTP/1.1 \(status) Scripted\r\n".utf8)
        for (name, value) in headers {
            head += Data("\(name): ".utf8) + (value.data(using: options.dispositionEncoding) ?? Data()) + Data("\r\n".utf8)
        }
        head += Data((options.sendsLength ? "Content-Length: \(body.count)\r\n\r\n" : "Connection: close\r\n\r\n").utf8)
        guard write(head, to: client) else { return false }
        var rest = drop >= 0 ? body.prefix(drop) : body
        let piece = options.bytesPerSecond.map { max(1, $0 / 50) } ?? 64 * 1024
        while !rest.isEmpty {
            guard write(rest.prefix(piece), to: client) else { return false }
            rest = rest.dropFirst(piece)
            if options.bytesPerSecond != nil { usleep(20_000) }
        }
        // macOS throws away what it has not handed over yet when a connection breaks. A real break leaves it time for that.
        if drop > 0 { usleep(100_000) }
        return drop < 0 && options.sendsLength
    }

    private func write(_ data: Data, to client: Int32) -> Bool {
        #if os(Linux)
        let flags = Int32(MSG_NOSIGNAL)
        #else
        let flags: Int32 = 0
        #endif
        return data.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let count = send(client, bytes.baseAddress! + sent, bytes.count - sent, flags)
                guard count > 0 else { return false }
                sent += count
            }
            return true
        }
    }
}
