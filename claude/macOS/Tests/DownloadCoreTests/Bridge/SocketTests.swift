import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import DownloadCore

/// A socket in a folder of its own. The path stays short enough for macOS.
private func temporarySocket() -> URL {
    URL(fileURLWithPath: "/tmp/mifdm-\(UUID().uuidString.prefix(8))/s")
}

/// The far end of a connection, with blocking reads that give up after 5 seconds.
private struct Peer {
    let input: Int32
    let output: Int32
    private var codec = NativeMessageCodec(limit: NativeMessageCodec.limitFromBrowser)

    init(socket url: URL) throws {
        input = try UnixSocket.connect(to: url)
        output = input
    }
    init(input: Int32, output: Int32) { self.input = input; self.output = output }

    func send(_ json: String) throws {
        let frame = try NativeMessageCodec.frame(Data(json.utf8), limit: NativeMessageCodec.limitFromBrowser)
        try FileHandle(fileDescriptor: output, closeOnDealloc: false).write(contentsOf: frame)
    }

    /// Nil when the other side closed the connection.
    mutating func receive() throws -> AppMessage? {
        while true {
            if let json = try codec.next() { return try JSONDecoder().decode(AppMessage.self, from: json) }
            try #require(UnixSocket.isReady(input, for: Int32(POLLIN), milliseconds: 5000), "nothing arrived")
            guard let data = UnixSocket.receive(input) else { return nil }
            codec.append(data)
        }
    }
}

private let hello = #"{"type":"hello","id":"h","browser":"Chrome","extensionVersion":"1.0.0","allowedOnAllSites":true}"#
private let download = #"{"type":"download","id":"d","url":"https://example.org/a.zip"}"#

@Suite(.timeLimit(.minutes(1))) struct BridgeServerTests {
    @Test func talksToSeveralClients() async throws {
        let server = try BridgeServer(socketURL: temporarySocket())
        defer { server.stop() }
        var events = server.events.makeAsyncIterator()
        var clients: [Peer] = []
        var ids: [BridgeServer.ClientID] = []
        for number in 0..<3 {
            let client = try Peer(socket: server.socketURL)
            try client.send(#"{"type":"ping","id":"\#(number)"}"#)
            guard case .message(.ping(let id), let from)? = await events.next() else { Issue.record("no ping"); return }
            #expect(id == "\(number)")
            clients.append(client)
            ids.append(from)
        }
        server.send(.pong(id: "1", appVersion: "9"), to: ids[1])
        server.sendToAll(.settings(id: nil, .init()))
        for number in 0..<3 {
            if number == 1 { #expect(try clients[1].receive() == .pong(id: "1", appVersion: "9")) }
            #expect(try clients[number].receive() == .settings(id: nil, .init()))
        }
        close(clients[2].input)
        guard case .disconnected(let gone)? = await events.next() else { Issue.record("no disconnect"); return }
        #expect(gone == ids[2])
    }

    @Test func invalidMessagesAreAnsweredAndDoNotEndTheConnection() async throws {
        let server = try BridgeServer(socketURL: temporarySocket())
        defer { server.stop() }
        var events = server.events.makeAsyncIterator()
        var client = try Peer(socket: server.socketURL)
        try client.send("not JSON")
        try client.send(#"{"type":"download","id":"x"}"#)
        #expect(try client.receive() == .declined(id: "x", reason: .invalidMessage))
        try client.send(#"{"type":"ping","id":"ok"}"#)
        guard case .message(.ping(let id), _)? = await events.next() else { Issue.record("no ping"); return }
        #expect(id == "ok")
    }

    @Test func aMessageThatIsTooLongEndsOnlyThatConnection() async throws {
        let server = try BridgeServer(socketURL: temporarySocket())
        defer { server.stop() }
        var client = try Peer(socket: server.socketURL)
        #expect(UnixSocket.send(Data([255, 255, 255, 255]), to: client.output))
        #expect(try client.receive() == nil)
        #expect(throws: Never.self) { try Peer(socket: server.socketURL) }
    }

    @Test func onlyThisUserCanUseTheSocket() throws {
        let server = try BridgeServer(socketURL: temporarySocket())
        defer { server.stop() }
        func mode(_ path: String) throws -> Int? { try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int }
        #expect(try mode(server.socketURL.path) == 0o600)
        #expect(try mode(server.socketURL.deletingLastPathComponent().path) == 0o700)
    }

    @Test func replacesASocketLeftByACrashButNotARunningApp() throws {
        let url = temporarySocket()
        let left = try UnixSocket.listen(at: url)
        close(left)
        #expect(FileManager.default.fileExists(atPath: url.path))

        let server = try BridgeServer(socketURL: url)
        #expect(throws: BridgeError.alreadyRunning) { try BridgeServer(socketURL: url) }
        server.stop()
        #expect(!FileManager.default.fileExists(atPath: url.path))
        try BridgeServer(socketURL: url).stop()
    }

    @Test func refusesPathsThatDoNotFit() {
        #expect(throws: BridgeError.pathTooLong) {
            try BridgeServer(socketURL: URL(fileURLWithPath: "/tmp/" + String(repeating: "x", count: 120)))
        }
    }
}

@Suite(.timeLimit(.minutes(1))) struct HostRelayTests {
    /// Runs a relay on its own thread. The test plays the browser.
    private func startRelay(socket: URL, secondsToOpen: Double = 0.3, openApp: @escaping @Sendable () -> Void = {}) -> Peer {
        let toRelay = Pipe(), fromRelay = Pipe()
        let input = dup(toRelay.fileHandleForReading.fileDescriptor), output = dup(fromRelay.fileHandleForWriting.fileDescriptor)
        Thread.detachNewThread {
            HostRelay(input: input, output: output, socketURL: socket, secondsToOpen: secondsToOpen, openApp: openApp).run()
            close(input)
            close(output)
        }
        return Peer(input: dup(fromRelay.fileHandleForReading.fileDescriptor), output: dup(toRelay.fileHandleForWriting.fileDescriptor))
    }

    @Test func passesMessagesBothWays() async throws {
        let server = try BridgeServer(socketURL: temporarySocket())
        defer { server.stop() }
        var browser = startRelay(socket: server.socketURL)
        var events = server.events.makeAsyncIterator()
        try browser.send(hello)
        guard case .message(.hello, let client)? = await events.next() else { Issue.record("no hello"); return }
        server.send(.settings(id: "h", .init(fileTypes: ["zip"])), to: client)
        #expect(try browser.receive() == .settings(id: "h", .init(fileTypes: ["zip"])))
        try browser.send(download)
        guard case .message(.download(let id, _), _)? = await events.next() else { Issue.record("no download"); return }
        server.send(.accepted(id: id), to: client)
        #expect(try browser.receive() == .accepted(id: "d"))
    }

    @Test func endsWhenTheBrowserClosesTheInput() throws {
        var browser = startRelay(socket: temporarySocket())
        close(browser.output)
        #expect(try browser.receive() == nil)
    }

    @Test func onlyMessagesThatNeedTheAppOpenIt() throws {
        let opened = Pipe()
        let mark = dup(opened.fileHandleForWriting.fileDescriptor)
        var browser = startRelay(socket: temporarySocket()) { _ = write(mark, "x", 1) }
        for (json, id) in [(hello, "h"), (#"{"type":"ping","id":"p"}"#, "p"), (#"{"type":"media","id":"m"}"#, "m")] {
            try browser.send(json)
            #expect(try browser.receive() == .declined(id: id, reason: .appNotOpen))
        }
        #expect(!UnixSocket.isReady(opened.fileHandleForReading.fileDescriptor, for: Int32(POLLIN), milliseconds: 0))
        try browser.send(download)
        #expect(try browser.receive() == .declined(id: "d", reason: .appNotOpen))
        #expect(opened.fileHandleForReading.readData(ofLength: 1).count == 1)
        close(browser.output)
    }

    @Test func waitsForTheAppItOpened() async throws {
        let url = temporarySocket()
        let (servers, continuation) = AsyncStream<BridgeServer>.makeStream()
        var browser = startRelay(socket: url, secondsToOpen: 10) {
            if let server = try? BridgeServer(socketURL: url) { continuation.yield(server) }
        }
        try browser.send(hello)
        #expect(try browser.receive() == .declined(id: "h", reason: .appNotOpen))
        try browser.send(download)
        var iterator = servers.makeAsyncIterator()
        let server = try #require(await iterator.next())
        defer { server.stop() }
        var events = server.events.makeAsyncIterator()
        // The app learns first which browser this is.
        guard case .message(.hello, _)? = await events.next() else { Issue.record("no hello"); return }
        guard case .message(.download(let id, _), let client)? = await events.next() else { Issue.record("no download"); return }
        server.send(.accepted(id: id), to: client)
        #expect(try browser.receive() == .accepted(id: "d"))
    }

    @Test func tellsTheExtensionWhenTheAppQuitsAndFindsItAgain() async throws {
        let url = temporarySocket()
        let first = try BridgeServer(socketURL: url)
        var browser = startRelay(socket: url)
        try browser.send(hello)
        var events = first.events.makeAsyncIterator()
        _ = await events.next()
        first.stop()
        #expect(try browser.receive() == .declined(id: "h", reason: .appNotOpen))
        let second = try BridgeServer(socketURL: url)
        defer { second.stop() }
        var laterEvents = second.events.makeAsyncIterator()
        guard case .message(.hello(_, let name, _, _), _)? = await laterEvents.next() else { Issue.record("no hello"); return }
        #expect(name == "Chrome")
    }

    /// Otherwise the extension would wait for ever, or hold a download until its time is over.
    @Test func declinesWhatTheAppLeftUnanswered() async throws {
        let server = try BridgeServer(socketURL: temporarySocket())
        var browser = startRelay(socket: server.socketURL)
        var events = server.events.makeAsyncIterator()
        try browser.send(hello)
        guard case .message(.hello, let client)? = await events.next() else { Issue.record("no hello"); return }
        try browser.send(#"{"type":"ping","id":"p"}"#)
        _ = await events.next()
        server.send(.pong(id: "p", appVersion: "9"), to: client)
        #expect(try browser.receive() == .pong(id: "p", appVersion: "9"))
        try browser.send(#"{"type":"media","id":"m","url":"https://example.org/a.m3u8","title":"A"}"#)
        _ = await events.next()
        try browser.send(download)
        _ = await events.next()
        server.stop()
        for id in ["h", "m", "d"] { #expect(try browser.receive() == .declined(id: id, reason: .appNotOpen)) }
        try browser.send(#"{"type":"ping","id":"q"}"#)
        #expect(try browser.receive() == .declined(id: "q", reason: .appNotOpen), "nothing is declined twice")
    }

    /// The real program, when this build has it next to the tests. A made-up home folder keeps it away from the real app.
    @Test func theBuiltHelperRelays() async throws {
        let folder = Bundle.allBundles.map(\.bundleURL).first { $0.pathExtension == "xctest" }?.deletingLastPathComponent()
            ?? URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        let helper = folder.appendingPathComponent("NativeMessagingHost")
        guard FileManager.default.isExecutableFile(atPath: helper.path) else { return }
        let home = URL(fileURLWithPath: "/tmp/mifdm-\(UUID().uuidString.prefix(8))")
        let server = try BridgeServer(socketURL: home.appendingPathComponent("Library/Application Support/.mifdm.sock"))
        defer { server.stop(); try? FileManager.default.removeItem(at: home) }

        let process = Process(), toHelper = Pipe(), fromHelper = Pipe()
        process.executableURL = helper
        process.environment = ["CFFIXED_USER_HOME": home.path]
        process.standardInput = toHelper
        process.standardOutput = fromHelper
        try process.run()
        defer { process.terminate() }
        var browser = Peer(input: fromHelper.fileHandleForReading.fileDescriptor, output: toHelper.fileHandleForWriting.fileDescriptor)
        try browser.send(hello)
        var events = server.events.makeAsyncIterator()
        guard case .message(.hello, let client)? = await events.next() else { Issue.record("no hello"); return }
        server.send(.settings(id: "h", .init()), to: client)
        #expect(try browser.receive() == .settings(id: "h", .init()))
        try toHelper.fileHandleForWriting.close()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }
}

@Suite(.timeLimit(.minutes(1))) struct TestFileServerTests {
    @Test func servesOneAttachment() async throws {
        let server = try TestFileServer()
        defer { server.stop() }
        #expect(server.url.host() == "127.0.0.1")
        let (data, response) = try await URLSession(configuration: .ephemeral).data(from: server.url)
        let reply = try #require(response as? HTTPURLResponse)
        #expect(reply.statusCode == 200)
        #expect(reply.value(forHTTPHeaderField: "Content-Disposition") == #"attachment; filename="test-download.bin""#)
        #expect(Int64(data.count) == reply.expectedContentLength && !data.isEmpty)
    }
}
