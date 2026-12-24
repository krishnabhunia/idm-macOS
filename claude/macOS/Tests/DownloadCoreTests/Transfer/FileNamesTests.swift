import Foundation
import Testing
@testable import DownloadCore

@Suite struct FileNamesTests {
    private let url = URL(string: "https://files.example.org/get/annual%20report.pdf?token=1")!

    @Test(arguments: [
        (#"attachment; filename="plain.zip""#, "plain.zip"),
        ("attachment; filename=token.zip", "token.zip"),
        ("attachment;filename = spaced.zip ; size=5", "spaced.zip"),
        (#"attachment; filename="with; semicolon \"quoted\".zip""#, "with; semicolon \"quoted\".zip"),
        ("attachment; filename=\"fallback.txt\"; filename*=UTF-8''na%C3%AFve%20%E2%82%AC.txt", "naïve €.txt"),
        ("attachment; filename*=iso-8859-1'en'%A3%20rates.txt; filename=other.txt", "£ rates.txt"),
        ("attachment; filename*=UTF-8''bad%ZZ.txt; filename=good.txt", "good.txt"),
        ("ATTACHMENT; FILENAME=UPPER.ZIP", "UPPER.ZIP"),
        (#"attachment; filename="../../etc/passwd.txt""#, "passwd.txt"),
        (#"attachment; filename="C:\Users\me\file.txt""#, "file.txt"),
        ("attachment; filename=\"caf\u{e9}.zip\"", "café.zip"),
        // The same name as UTF-8 bytes read as Latin-1.
        ("attachment; filename=\"caf\u{c3}\u{a9}.zip\"", "café.zip"),
        ("attachment; filename=\"日本.zip\"", "日本.zip"),
    ])
    func readsContentDisposition(header: String, name: String) {
        #expect(FileNames.suggested(disposition: header, url: url) == name)
    }

    @Test func fallsBackToTheURL() {
        #expect(FileNames.suggested(disposition: nil, url: url) == "annual report.pdf")
        #expect(FileNames.suggested(disposition: "inline", url: url) == "annual report.pdf")
        #expect(FileNames.suggested(disposition: nil, url: URL(string: "https://example.org/")!) == nil)
        #expect(FileNames.suggested(disposition: nil, url: URL(string: "https://example.org")!) == nil)
        #expect(FileNames.suggested(disposition: nil, url: URL(string: "https://example.org/a%2Fb.zip")!)?.contains("/") == false)
    }

    @Test(arguments: [
        ("report", "application/pdf", "report.pdf"), ("report v1.2", "application/pdf", "report v1.2.pdf"),
        ("report.PDF", "application/pdf", "report.PDF"), ("data.7z", "application/zip", "data.7z"),
        ("blob", "application/octet-stream", "blob"), ("page", "text/html", "page.html"),
    ])
    func addsAMissingExtension(name: String, type: String, result: String) {
        #expect(FileNames.suggested(disposition: "attachment; filename=\"\(name)\"", url: url, mimeType: type) == result)
    }

    @Test(arguments: [
        ("a/b:c\\d.txt", "a_b_c_d.txt"), ("...hidden.txt", "hidden.txt"), ("tab\tline\nnull\0.txt", "tablinenull.txt"),
        ("  spaces.txt  ", "spaces.txt"), ("..", "download"), ("", "download"),
        ("invoice\u{202E}fdp.exe", "invoicefdp.exe"), ("👨‍👩‍👧 family.jpg", "👨‍👩‍👧 family.jpg"),
    ])
    func sanitises(name: String, result: String) { #expect(FileNames.sanitise(name) == result) }

    @Test func shortensLongNamesButKeepsTheExtension() {
        for name in [String(repeating: "a", count: 400) + ".tar.gz", String(repeating: "日", count: 200) + ".pdf", String(repeating: "x", count: 300)] {
            let short = FileNames.sanitise(name)
            #expect(short.utf8.count <= 255)
            #expect(short.utf8.count > 250)
            #expect((short as NSString).pathExtension == (name as NSString).pathExtension)
        }
    }

    @Test func findsAFreeName() throws {
        let folder = try TemporaryFolder()
        #expect(FileNames.unique("a.pdf", in: folder.url) == "a.pdf")
        try Data().write(to: folder.url.appendingPathComponent("a.pdf"))
        #expect(FileNames.unique("a.pdf", in: folder.url) == "a (2).pdf")
        #expect(FileNames.unique("a.pdf", in: folder.url, taken: ["A (2).PDF"]) == "a (3).pdf")
        #expect(FileNames.unique("b.tar.gz", in: folder.url, taken: ["b.tar.gz"]) == "b (2).tar.gz")
        #expect(FileNames.unique("README", in: folder.url, taken: ["readme"]) == "README (2)")
        let long = String(repeating: "x", count: 251) + ".pdf"
        let other = FileNames.unique(long, in: folder.url, taken: [long])
        #expect(other.utf8.count == 255)
        #expect(other.hasSuffix(" (2).pdf"))
    }
}
