import Foundation

/// The work of the small helper program the browser starts: it passes messages between the browser, on `input` and `output`,
/// and the running app, on a socket. It answers "declined, appNotOpen" itself when it cannot reach the app.
///
/// When the app is closed, only a message that needs it opens it: a download, a list of links or a chosen video quality.
/// Otherwise starting a browser would start the app, and quitting the app would open it again.
public final class HostRelay {
    private struct Header: Decodable {
        let type: String
        let id: String
        var needsApp: Bool { ["download", "links", "downloadMedia"].contains(type) }
    }

    private let input: Int32
    private let output: Int32
    private let socketURL: URL
    private let openApp: () -> Void
    private let secondsToOpen: Double

    private var fromBrowser = NativeMessageCodec(limit: NativeMessageCodec.limitFromBrowser)
    private var fromApp = NativeMessageCodec(limit: NativeMessageCodec.limitToBrowser)
    private var app: Int32?
    /// Sent again after every new connection, so the app always knows which browser this is.
    private var hello: (header: Header, json: Data)?
    /// Messages the app got but has not answered.
    private var unanswered: [Header] = []

    public init(input: Int32, output: Int32, socketURL: URL, secondsToOpen: Double = 5, openApp: @escaping () -> Void) {
        self.input = input
        self.output = output
        self.socketURL = socketURL
        self.secondsToOpen = secondsToOpen
        self.openApp = openApp
    }

    /// Returns when the browser closes `input`.
    public func run() {
        defer { if let app { close(app) } }
        while true {
            // `poll` skips a negative descriptor. Without the app, look for it again every 2 seconds.
            var entries = [pollfd(fd: input, events: Int16(POLLIN), revents: 0), pollfd(fd: app ?? -1, events: Int16(POLLIN), revents: 0)]
            guard poll(&entries, 2, app == nil ? 2000 : -1) >= 0 else {
                if errno == EINTR { continue }
                return
            }
            if entries[1].revents != 0 { readFromApp() }
            if entries[0].revents != 0 {
                guard let data = UnixSocket.receive(input) else { return }
                fromBrowser.append(data)
                do {
                    while let json = try fromBrowser.next() { passOn(json) }
                } catch {
                    return
                }
            }
            if app == nil && hello != nil { connect() }
        }
    }

    private func passOn(_ json: Data) {
        guard let header = try? JSONDecoder().decode(Header.self, from: json) else { return }
        if header.type == "hello" {
            hello = (header, json)
            // Connecting sends it.
            if app == nil ? connect() : sendToApp(json) { return }
        } else {
            if app == nil && !connect() && header.needsApp { openAppAndConnect() }
            if app != nil && sendToApp(json) {
                unanswered.append(header)
                return
            }
        }
        decline(header)
    }

    @discardableResult
    private func connect() -> Bool {
        guard let fd = try? UnixSocket.connect(to: socketURL) else { return false }
        app = fd
        fromApp = NativeMessageCodec(limit: NativeMessageCodec.limitToBrowser)
        return hello.map { sendToApp($0.json) } ?? true
    }

    private func openAppAndConnect() {
        openApp()
        let deadline = Date(timeIntervalSinceNow: secondsToOpen)
        while !connect() && Date() < deadline { usleep(100_000) }
    }

    private func sendToApp(_ json: Data) -> Bool {
        guard let app, let frame = try? NativeMessageCodec.frame(json, limit: NativeMessageCodec.limitFromBrowser),
              UnixSocket.send(frame, to: app) else {
            lostApp()
            return false
        }
        return true
    }

    private func readFromApp() {
        guard let app else { return }
        guard let data = UnixSocket.receive(app) else { return lostApp() }
        fromApp.append(data)
        do {
            // Whole messages only: half a message would leave the browser unable to read what follows.
            while let json = try fromApp.next() {
                struct Answer: Decodable { let id: String }
                if let answer = try? JSONDecoder().decode(Answer.self, from: json) { unanswered.removeAll { $0.id == answer.id } }
                write(json)
            }
        } catch {
            lostApp()
        }
    }

    private func lostApp() {
        if let app { close(app) }
        app = nil
        // A second answer to `hello` tells the extension that the app is gone. It comes first, so the extension knows why
        // the others are declined.
        if let hello { decline(hello.header) }
        unanswered.forEach(decline)
        unanswered = []
    }

    private func decline(_ header: Header) {
        if let json = try? JSONEncoder().encode(AppMessage.declined(id: header.id, reason: .appNotOpen)) { write(json) }
    }

    private func write(_ json: Data) {
        guard let frame = try? NativeMessageCodec.frame(json, limit: NativeMessageCodec.limitToBrowser) else { return }
        try? FileHandle(fileDescriptor: output, closeOnDealloc: false).write(contentsOf: frame)
    }
}
