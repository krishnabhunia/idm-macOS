import Foundation

/// Serves one small file on this computer only, for "Send a test download". It needs no internet.
public final class TestFileServer {
    public let url: URL
    private let listener: any DispatchSourceRead

    public init() throws {
        let fd = try UnixSocket.open(AF_INET)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        // Port 0: any free port. `getsockname` tells which one it became.
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let isListening = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, size) == 0 && listen(fd, 8) == 0 && getsockname(fd, $0, &size) == 0
            }
        }
        guard isListening else {
            let code = errno
            close(fd)
            throw BridgeError.system(call: "listen", code: code)
        }
        UnixSocket.setNonBlocking(fd)
        url = URL(string: "http://127.0.0.1:\(UInt16(bigEndian: address.sin_port))/\(UUID().uuidString)/test-download.bin")!
        listener = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .global())
        listener.setEventHandler {
            let connection = accept(fd, nil, nil)
            // Each on its own: browsers open spare connections that stay silent.
            if connection >= 0 { DispatchQueue.global().async { Self.answer(connection) } }
        }
        listener.setCancelHandler { close(fd) }
        listener.resume()
    }

    public func stop() { listener.cancel() }

    private static func answer(_ fd: Int32) {
        defer { close(fd) }
        UnixSocket.prepare(fd)
        UnixSocket.setNonBlocking(fd)
        var request = Data()
        while request.range(of: Data("\r\n\r\n".utf8)) == nil {
            guard request.count < 65536, UnixSocket.isReady(fd, for: Int32(POLLIN), milliseconds: 5000),
                  let data = UnixSocket.receive(fd) else { return }
            request.append(data)
        }
        let body = Data("This is a test file from \(AppIdentity.displayName). You can delete it.\n".utf8)
        let head = """
            HTTP/1.1 200 OK\r
            Content-Type: application/octet-stream\r
            Content-Disposition: attachment; filename="test-download.bin"\r
            Content-Length: \(body.count)\r
            Cache-Control: no-store\r
            Connection: close\r
            \r

            """
        _ = UnixSocket.send(Data(head.utf8) + body, to: fd)
    }
}
