import Foundation

/// The app's end of the socket. Every connected browser is one client: its helper relays the extension's messages.
///
/// `@unchecked Sendable`: everything that changes is only touched on `queue`.
public final class BridgeServer: @unchecked Sendable {
    public typealias ClientID = UUID

    public enum Event: Sendable {
        case message(BrowserMessage, from: ClientID)
        case disconnected(ClientID)
    }

    private struct Client {
        let fd: Int32
        let source: any DispatchSourceRead
        var codec = NativeMessageCodec(limit: NativeMessageCodec.limitFromBrowser)
    }

    /// One reader only.
    public let events: AsyncStream<Event>
    private let continuation: AsyncStream<Event>.Continuation
    let socketURL: URL
    private let queue = DispatchQueue(label: "bridge-server")
    private var listener: (any DispatchSourceRead)?
    private var clients: [ClientID: Client] = [:]

    /// Starts listening. Throws `BridgeError.alreadyRunning` when another copy of the app does so already.
    public init(socketURL: URL) throws {
        self.socketURL = socketURL
        (events, continuation) = AsyncStream.makeStream()
        let fd = try UnixSocket.listen(at: socketURL)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptClients(on: fd) }
        source.setCancelHandler { close(fd) }
        listener = source
        source.resume()
    }

    public func send(_ message: AppMessage, to client: ClientID) {
        queue.async { self.write(message, to: client) }
    }

    public func sendToAll(_ message: AppMessage) {
        queue.async { for client in self.clients.keys { self.write(message, to: client) } }
    }

    /// Closes every connection and removes the socket file.
    public func stop() {
        queue.sync {
            guard let listener else { return }
            unlink(socketURL.path)
            listener.cancel()
            self.listener = nil
            for client in clients.values { client.source.cancel() }
            clients = [:]
            continuation.finish()
        }
    }

    private func acceptClients(on listeningSocket: Int32) {
        while true {
            let fd = accept(listeningSocket, nil, nil)
            guard fd >= 0 else { return }
            guard UnixSocket.peerIsThisUser(fd) else { close(fd); continue }
            UnixSocket.prepare(fd)
            UnixSocket.setNonBlocking(fd)
            let id = ClientID()
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [weak self] in self?.read(from: id) }
            source.setCancelHandler { close(fd) }
            clients[id] = Client(fd: fd, source: source)
            source.resume()
        }
    }

    private func read(from id: ClientID) {
        guard let client = clients[id], let data = UnixSocket.receive(client.fd) else { return drop(id) }
        clients[id]?.codec.append(data)
        do {
            while let json = try clients[id]?.codec.next() { handle(json, from: id) }
        } catch {
            drop(id)
        }
    }

    private func handle(_ json: Data, from id: ClientID) {
        struct Header: Decodable { let id: String }
        let decoder = JSONDecoder()
        if let message = try? decoder.decode(BrowserMessage.self, from: json) {
            continuation.yield(.message(message, from: id))
        } else if let header = try? decoder.decode(Header.self, from: json) {
            write(.declined(id: header.id, reason: .invalidMessage), to: id)
        }
    }

    private func write(_ message: AppMessage, to id: ClientID) {
        guard let client = clients[id], let json = try? JSONEncoder().encode(message),
              let frame = try? NativeMessageCodec.frame(json, limit: NativeMessageCodec.limitToBrowser) else { return }
        if !UnixSocket.send(frame, to: client.fd) { drop(id) }
    }

    private func drop(_ id: ClientID) {
        guard let client = clients.removeValue(forKey: id) else { return }
        client.source.cancel()
        continuation.yield(.disconnected(id))
    }
}
