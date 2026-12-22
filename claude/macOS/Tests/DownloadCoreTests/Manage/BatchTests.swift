import Foundation
import Testing
@testable import DownloadCore

@Suite struct NumberedPatternTests {
    private func names(_ pattern: String, _ range: NumberedPattern.Range) throws -> [String] {
        try NumberedPattern(pattern: pattern, range: range).urls().get().map(\.lastPathComponent)
    }
    private func problem(_ pattern: String, _ range: NumberedPattern.Range) -> NumberedPattern.Problem? {
        if case .failure(let problem) = NumberedPattern(pattern: pattern, range: range).urls() { problem } else { nil }
    }
    private let address = "https://files.example.org/slides/lecture-*.pdf"

    @Test func padsWithZeros() throws {
        let names = try names(address, .numbers(from: 1, to: 12, digits: 2))
        #expect(names.count == 12)
        #expect(names.prefix(2) == ["lecture-01.pdf", "lecture-02.pdf"])
        #expect(names.last == "lecture-12.pdf")
    }

    @Test func numbersLongerThanThePaddingStayWhole() throws {
        #expect(try names(address, .numbers(from: 99, to: 101, digits: 2)) == ["lecture-99.pdf", "lecture-100.pdf", "lecture-101.pdf"])
    }

    @Test func countsDown() throws {
        #expect(try names(address, .numbers(from: 3, to: 1, digits: 1)) == ["lecture-3.pdf", "lecture-2.pdf", "lecture-1.pdf"])
        #expect(try names(address, .letters(from: "c", to: "a")) == ["lecture-c.pdf", "lecture-b.pdf", "lecture-a.pdf"])
    }

    @Test func oneValueIsEnough() throws {
        #expect(try names(address, .numbers(from: 7, to: 7, digits: 3)) == ["lecture-007.pdf"])
    }

    @Test func refusesRangesThatMakeNoSense() {
        #expect(problem(address, .letters(from: "a", to: "Z")) == .emptyRange)
        #expect(problem(address, .letters(from: "1", to: "5")) == .emptyRange)
        #expect(problem(address, .letters(from: "ä", to: "z")) == .emptyRange)
        #expect(problem(address, .numbers(from: -1, to: 5, digits: 1)) == .emptyRange)
    }

    @Test func limitsTheNumberOfFiles() throws {
        #expect(try names(address, .numbers(from: 1, to: 10_000, digits: 1)).count == 10_000)
        #expect(problem(address, .numbers(from: 0, to: 10_000, digits: 1)) == .tooMany(limit: 10_000))
        #expect(problem(address, .numbers(from: 0, to: .max, digits: 1)) == .tooMany(limit: 10_000))
    }

    @Test func needsExactlyOneStar() {
        #expect(problem("https://example.org/a.pdf", .numbers(from: 1, to: 2, digits: 1)) == .noStar)
        #expect(problem("https://example.org/*/*.pdf", .numbers(from: 1, to: 2, digits: 1)) == .noStar)
    }

    @Test(arguments: ["lecture-*.pdf", "ftp://example.org/*.pdf", "https:///*.pdf"])
    func needsAWebAddress(_ pattern: String) {
        #expect(problem(pattern, .numbers(from: 1, to: 2, digits: 1)) == .notAURL)
    }
}

@Suite struct LinkExtractorTests {
    private func links(_ text: String) -> [String] { LinkExtractor.urls(in: text).map(\.absoluteString) }

    @Test func dropsPunctuationOfTheSentence() {
        #expect(links("See https://example.org/a.zip, then (https://example.org/b.zip). Or https://example.org/c.zip!") ==
            ["https://example.org/a.zip", "https://example.org/b.zip", "https://example.org/c.zip"])
    }

    @Test func keepsBracketsThatBelongToTheURL() {
        #expect(links("https://example.org/File_(1).zip and (https://example.org/File_(2).zip)") ==
            ["https://example.org/File_(1).zip", "https://example.org/File_(2).zip"])
    }

    @Test func keepsTheOrderAndDropsRepeats() {
        #expect(links("https://example.org/b https://example.org/a\nhttps://example.org/b") == ["https://example.org/b", "https://example.org/a"])
    }

    @Test func readsHTMLAndLists() {
        #expect(links(#"<a href="https://example.org/a?x=1&y=2">A</a>;http://example.org/b,https://example.org/c"#) ==
            ["https://example.org/a?x=1&y=2", "http://example.org/b", "https://example.org/c"])
    }

    @Test func aURLInsideAnotherIsNotALinkOfItsOwn() {
        #expect(links("https://archive.example.org/web/https://example.org/a.zip") == ["https://archive.example.org/web/https://example.org/a.zip"])
    }

    @Test func ignoresOtherSchemesAndPlainText() {
        #expect(links("ftp://example.org/a mailto:a@example.org www.example.org https:// nothing").isEmpty)
        #expect(links("") == [])
    }

    @Test func acceptsCapitalLetters() {
        #expect(links("HTTPS://example.org/A.ZIP").count == 1)
    }
}

@Suite struct SitePatternTests {
    private func matches(_ pattern: String, _ url: String) -> Bool { SitePattern(pattern).matches(URL(string: url)!) }

    @Test func plainHostMatchesOnlyThatHost() {
        #expect(matches("files.example.org", "https://Files.Example.org/a/b.zip"))
        #expect(matches("files.example.org", "https://files.example.org"))
        #expect(!matches("files.example.org", "https://example.org/a.zip"))
        #expect(!matches("example.org", "https://badexample.org/"))
        #expect(!matches("example.org", "https://example.org.evil.example/"))
    }

    @Test func starMatchesSubdomains() {
        #expect(matches("*.example.org", "https://a.b.example.org/x"))
        #expect(!matches("*.example.org", "https://example.org/x"))
        #expect(!matches("*.example.org", "https://badexample.org/x"))
    }

    @Test func pathMatchesWholeFolders() {
        #expect(matches("files.example.org/staff/*", "https://files.example.org/staff/a/b.zip"))
        #expect(matches("files.example.org/staff/*", "https://files.example.org/staff/"))
        #expect(!matches("files.example.org/staff/*", "https://files.example.org/staffroom/b.zip"))
        #expect(!matches("files.example.org/staff/*", "https://files.example.org/staff/../public/b.zip"))
        #expect(matches("files.example.org/staff", "https://files.example.org/staff/b.zip"))
        #expect(!matches("files.example.org/staff", "https://files.example.org/staffroom"))
    }

    @Test func acceptsAPastedURL() {
        #expect(matches("https://files.example.org/", "https://files.example.org/a.zip"))
        #expect(!matches("", "https://files.example.org/a.zip"))
    }

    @Test func aPortCountsWhenThePatternHasOne() {
        #expect(matches("files.example.org:8080", "https://files.example.org:8080/a.zip"))
        #expect(matches("files.example.org:443", "https://files.example.org/a.zip"))
        #expect(!matches("files.example.org:8080", "https://files.example.org/a.zip"))
        #expect(matches("files.example.org", "https://files.example.org:8080/a.zip"))
        #expect(matches("files.example.org:8080/staff/*", "https://files.example.org:8080/staff/a.zip"))
        #expect(matches("[::1]:8080", "http://[::1]:8080/a.zip"))
        #expect(!matches("[::1]", "http://[::2]/a.zip"))
    }

    @Test func aLoginIsForHTTPSUnlessItSaysOtherwise() {
        func matches(_ pattern: String, _ url: String) -> Bool {
            [SiteLogin(pattern: pattern, userName: "")].best(for: URL(string: url)!) != nil
        }
        for pattern in ["files.example.org", "https://files.example.org"] {
            #expect(matches(pattern, "https://files.example.org/a.zip"))
            #expect(!matches(pattern, "http://files.example.org/a.zip"))
            #expect(!matches(pattern, "https://files.example.org:8443/a.zip"))
        }
        #expect(matches("http://files.example.org", "http://files.example.org/a.zip"))
        #expect(matches("HTTP://files.example.org/", "https://files.example.org/a.zip"))
        #expect(!matches("http://files.example.org", "http://files.example.org:8080/a.zip"))
        #expect(matches("http://files.example.org:8080", "http://files.example.org:8080/a.zip"))
        #expect(!matches("files.example.org:8080", "http://files.example.org:8080/a.zip"))
    }

    @Test func mostSpecificLoginWins() {
        let logins = ["*.example.org", "files.example.org", "files.example.org/staff/*"].map { SiteLogin(pattern: $0, userName: $0) }
        #expect(logins.best(for: URL(string: "https://files.example.org/staff/a.zip")!)?.pattern == "files.example.org/staff/*")
        #expect(logins.best(for: URL(string: "https://files.example.org/a.zip")!)?.pattern == "files.example.org")
        #expect(logins.best(for: URL(string: "https://www.example.org/a.zip")!)?.pattern == "*.example.org")
        #expect(logins.best(for: URL(string: "https://example.com/a.zip")!) == nil)
    }
}

@Suite struct LocalNamesTests {
    @Test(arguments: [("https://example.org/a/My%20file.zip", "My file.zip"), ("https://example.org/", "index.html"), ("https://example.org/a/", "index.html"),
                      ("https://example.org", "index.html"), ("https://example.org/get?id=1", "get")])
    func nameFromURL(_ url: String, _ name: String) { #expect(LocalNames.name(from: URL(string: url)!) == name) }

    @Test func movesAcrossVolumesWithoutOverwriting() async throws {
        let files = FileManager.default
        let volume = try SecondVolume()
        defer { volume.remove() }
        try #require(FileMover.volume(of: volume.folder) != FileMover.volume(of: files.temporaryDirectory))
        let folder = volume.folder.appendingPathComponent("manager-\(UUID())", isDirectory: true)
        let part = files.temporaryDirectory.appendingPathComponent("\(UUID()).part")
        defer { try? files.removeItem(at: folder) }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: folder.appendingPathComponent("a.zip"))
        try Data("new".utf8).write(to: part)
        let target = try await FileMover().move(part, to: folder, named: "a.zip")
        #expect(target.lastPathComponent == "a (2).zip")
        #expect(try Data(contentsOf: target) == Data("new".utf8))
        #expect(try files.contentsOfDirectory(atPath: folder.path).sorted() == ["a (2).zip", "a.zip"])
        #expect(!files.fileExists(atPath: part.path))
    }
}

/// Linux has a volume in memory. On a Mac a small disk image is opened.
private struct SecondVolume {
    let folder: URL

    #if os(macOS)
    private let image: URL

    init() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("volume-\(UUID())")
        image = base.appendingPathExtension("sparseimage")
        folder = base
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Self.hdiutil("create", "-size", "100m", "-type", "SPARSE", "-fs", "APFS", "-volname", "Second", image.path)
        try Self.hdiutil("attach", image.path, "-nobrowse", "-mountpoint", folder.path)
    }

    func remove() {
        try? Self.hdiutil("detach", folder.path, "-force")
        for url in [folder, image] { try? FileManager.default.removeItem(at: url) }
    }

    private static func hdiutil(_ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0, "hdiutil \(arguments)")
    }
    #else
    init() throws { folder = URL(fileURLWithPath: "/dev/shm", isDirectory: true) }
    func remove() {}
    #endif
}
