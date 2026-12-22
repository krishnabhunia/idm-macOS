import Foundation
import Testing
@testable import DownloadCore

@Suite struct MessageTests {
    private func json(_ value: some Encodable) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
    }

    private func browserMessage(_ json: String) throws -> BrowserMessage {
        try JSONDecoder().decode(BrowserMessage.self, from: Data(json.utf8))
    }

    @Test func everyMessageSurvivesARoundTrip() throws {
        let url = try #require(URL(string: "https://example.org/a.zip?x=1"))
        let page = URL(string: "https://example.org/page")
        let fromBrowser: [BrowserMessage] = [
            .hello(id: "1", browser: "Chrome", extensionVersion: "1.0.0", allowedOnAllSites: true),
            .download(id: "2", .init(url: url, finalURL: page, fileName: "a.zip", mimeType: "application/zip", size: 12, referrer: "r",
                                     userAgent: "u", cookies: "a=b", page: page, askedByUser: true)),
            .links(id: "3", .init(page: page, links: [.init(url: url, text: "A")], selected: true, userAgent: "u", cookies: "c")),
            .media(id: "4", .init(url: url, title: "Lecture", page: page, mimeType: "video/mp4", referrer: "r", userAgent: "u", cookies: "c")),
            .downloadMedia(id: "5", mediaID: UUID(), variantID: "v"),
            .ping(id: "6"),
        ]
        for message in fromBrowser {
            #expect(try JSONDecoder().decode(BrowserMessage.self, from: JSONEncoder().encode(message)) == message)
        }
        let media = FoundMedia(title: "Lecture", page: page, variants: [
            .init(id: "v", label: "1080p MP4", container: "mp4", size: 5, sizeIsEstimate: true, source: .hls(video: url, audio: nil)),
        ])
        let toBrowser: [AppMessage] = [
            .settings(id: nil, .init(fileTypes: ["zip"], smallestBytes: 1, excludedSites: ["a.example"], showsVideoButton: false)),
            .settings(id: "1", .init(captures: false)), .accepted(id: "2"), .declined(id: "3", reason: .onlyBrowserCanFetch),
            .mediaFound(id: "4", media), .pong(id: "5", appVersion: "1.0.0"), .returnToBrowser(url: url), .testDownload(url: url),
        ]
        for message in toBrowser {
            #expect(try JSONDecoder().decode(AppMessage.self, from: JSONEncoder().encode(message)) == message)
        }
    }

    @Test func messagesAreFlatForJavaScript() throws {
        let url = try #require(URL(string: "https://example.org/a.zip"))
        let download = try json(BrowserMessage.download(id: "7", .init(url: url, size: 9)))
        #expect(download["type"] as? String == "download")
        #expect(download["id"] as? String == "7")
        #expect(download["url"] as? String == "https://example.org/a.zip")
        #expect(download["size"] as? Int == 9)

        let settings = try json(AppMessage.settings(id: nil, .init(fileTypes: ["zip"])))
        #expect(settings["type"] as? String == "settings")
        #expect(settings["fileTypes"] as? [String] == ["zip"])
        #expect(settings["id"] == nil)
        #expect(try json(AppMessage.declined(id: "1", reason: .appNotOpen))["reason"] as? String == "appNotOpen")
    }

    @Test func missingOptionalFieldsAreFilledIn() throws {
        #expect(try browserMessage(#"{"type":"hello","id":"1","browser":"Brave","extensionVersion":"1.0.0"}"#)
            == .hello(id: "1", browser: "Brave", extensionVersion: "1.0.0", allowedOnAllSites: false))
        let url = try #require(URL(string: "https://example.org/a"))
        #expect(try browserMessage(#"{"type":"download","id":"1","url":"https://example.org/a","size":"odd","page":"","new":1}"#)
            == .download(id: "1", .init(url: url)))
    }

    @Test func unusableLinksAreLeftOut() throws {
        let message = try browserMessage(#"{"type":"links","id":"1","links":[{"url":""},{"url":"https://example.org/a","text":"A"},{}]}"#)
        let url = try #require(URL(string: "https://example.org/a"))
        #expect(message == .links(id: "1", .init(links: [.init(url: url, text: "A")])))
    }

    @Test(arguments: ["{}", "[]", "", "null", #"{"type":"ping"}"#, #"{"type":"unknown","id":"1"}"#, #"{"type":"download","id":"1"}"#,
                      #"{"type":"downloadMedia","id":"1","mediaID":"x","variantID":"v"}"#])
    func invalidMessagesThrow(_ json: String) {
        #expect(throws: (any Error).self) { try browserMessage(json) }
    }
}

@Suite struct NativeMessageCodecTests {
    @Test func readsMessagesThatArriveInPieces() throws {
        let messages = ["{}", #"{"a":"é"}"#, String(repeating: "x", count: 300)].map { Data($0.utf8) }
        var codec = NativeMessageCodec(limit: 1000)
        var received: [Data] = []
        for byte in try messages.map({ try NativeMessageCodec.frame($0, limit: 1000) }).joined() {
            codec.append(Data([byte]))
            while let message = try codec.next() { received.append(message) }
        }
        #expect(received == messages)
    }

    @Test func readsSeveralMessagesAtOnce() throws {
        var codec = NativeMessageCodec(limit: 100)
        codec.append(try NativeMessageCodec.frame(Data("1".utf8), limit: 100) + NativeMessageCodec.frame(Data("22".utf8), limit: 100))
        #expect(try codec.next() == Data("1".utf8))
        #expect(try codec.next() == Data("22".utf8))
        #expect(try codec.next() == nil)
    }

    @Test func lengthUsesTheComputersByteOrder() throws {
        let frame = try NativeMessageCodec.frame(Data(count: 258), limit: 300)
        #expect(Array(frame.prefix(4)) == withUnsafeBytes(of: UInt32(258)) { Array($0) })
    }

    @Test func refusesMessagesOverTheLimit() throws {
        let tooLong = Data(count: NativeMessageCodec.limitToBrowser + 1)
        #expect(throws: NativeMessageCodec.TooLong.self) { try NativeMessageCodec.frame(tooLong, limit: NativeMessageCodec.limitToBrowser) }
        var codec = NativeMessageCodec(limit: 10)
        codec.append(withUnsafeBytes(of: UInt32(11)) { Data($0) })
        #expect(throws: NativeMessageCodec.TooLong(length: 11)) { try codec.next() }
    }
}

@Suite struct HostManifestTests {
    private let helper = URL(fileURLWithPath: "/Applications/Some App.app/Contents/Helpers/NativeMessagingHost")

    @Test func chromiumManifestAllowsOnlyThisExtension() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try HostManifest(helper: helper, family: .chromium).write(to: folder)
        let data = try Data(contentsOf: folder.appendingPathComponent("io.github.krishnabhunia.mac_internet_files_download_manager.json"))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["name"] as? String == "io.github.krishnabhunia.mac_internet_files_download_manager")
        #expect(json["path"] as? String == "/Applications/Some App.app/Contents/Helpers/NativeMessagingHost")
        #expect(json["type"] as? String == "stdio")
        #expect(json["allowed_origins"] as? [String] == ["chrome-extension://pnkdgnhdoelbgedijakkehkakgphljff/"])
        #expect(json["allowed_extensions"] == nil)
        #expect(HostManifest(in: folder) == HostManifest(helper: helper, family: .chromium))
    }

    @Test func firefoxManifestNamesTheExtension() throws {
        let manifest = HostManifest(helper: helper, family: .firefox)
        #expect(manifest.allowedExtensions == [AppIdentity.firefoxExtensionID])
        #expect(manifest.allowedOrigins == nil)
    }

    @Test func missingManifestIsNil() {
        #expect(HostManifest(in: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)) == nil)
    }
}
