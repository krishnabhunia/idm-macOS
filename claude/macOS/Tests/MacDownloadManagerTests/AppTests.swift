import AppKit
import CoreServices
import DownloadCore
import Observation
import Testing
@testable import MacDownloadManager

@MainActor
@Observable
private final class Counter { var value = 0 }

@MainActor
@Suite struct AppTests {
    @Test func promptTitles() {
        let model = Samples.model()
        #expect(Prompt.addURL.title(model) == "Add URL")
        #expect(Prompt.status(Samples.ubuntu).title(model) == "64% ubuntu-26.04-desktop-amd64.iso")
        #expect(Prompt.status(Samples.lecture8).title(model) == "About 39% lecture-08-attention.mp4")
        #expect(Prompt.getInfo(Samples.dataset).title(model) == "dataset-archive.tar.gz")
        #expect(Prompt.queueReport(Samples.report).title(model) == "Night queue finished with problems")
        #expect(Prompt.linkList(.browser(LinkList(page: URL(string: "https://data.example.org/a"), links: []))).title(model)
            == "Links from data.example.org")
        #expect(Prompt.settings(.siteLogins).title(model) == "Site logins")
        #expect(Prompt.connect(.chrome).title(model) == "Connect Chrome")
    }

    @Test func promptsOfTheSameKindShareAWindow() {
        let id = UUID()
        #expect(Prompt.settings(.general).windowKey == Prompt.settings(.proxy).windowKey)
        #expect(Prompt.fileInfo(pending: id).windowKey == Prompt.duplicate(pending: id).windowKey)
        #expect(Prompt.status(id).windowKey != Prompt.status(UUID()).windowKey)
        #expect(Prompt.status(id).windowKey != Prompt.finished(id).windowKey)
    }

    @Test func macOSHasEverySymbol() {
        let names = ToolbarButton.allCases.map(\.symbol) + MainSymbol.all
            + [DownloadCategory.Symbol.compressed, .documents, .music, .programs, .video, .custom].map(\.systemImage)
        for name in names {
            #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "\(name)")
        }
    }

    @Test func toolbarHasEveryButtonOnce() {
        #expect(ToolbarButton.groups.flatMap(\.self) == ToolbarButton.allCases)
    }

    @Test func pausingAndResumingFollowTheState() {
        #expect(DownloadState.paused.canBeResumed)
        #expect(!DownloadState.urlExpired.canBeResumed, "it needs a new URL first")
        #expect(DownloadState.downloading.canBePaused)
        #expect(DownloadState.waiting.canBePaused)
        #expect(!DownloadState.finished.canBePaused && !DownloadState.finished.canBeResumed)
    }

    @Test func showingADownloadClearsWhatHidesIt() {
        let model = Samples.model()
        model.sidebar = .finished
        model.searchText = "flac"
        model.show(Samples.ubuntu)
        #expect(model.sidebar == .all)
        #expect(model.searchText.isEmpty)
        #expect(model.selectedItems.map(\.id) == [Samples.ubuntu])
    }

    @Test func observerRunsAgainAfterChanges() async throws {
        let counter = Counter()
        var seen: [Int] = []
        let observer = StateObserver { seen.append(counter.value) }
        counter.value = 1
        counter.value = 2
        try await Task.sleep(for: .milliseconds(50))
        #expect(seen == [0, 2])
        withExtendedLifetime(observer) {}
    }
}

@MainActor
@Suite struct WindowTests {
    @Test func eachPromptHasOneWindow() throws {
        _ = NSApplication.shared
        let model = Samples.model(), windows = WindowManager(model: model)
        let prompt = Prompt.confirmRemove([Samples.dataset])
        windows.open(prompt)
        windows.open(prompt)
        let open = NSApp.windows.filter { $0 is PromptWindow && $0.isVisible && !before.contains(ObjectIdentifier($0)) }
        #expect(open.count == 1)
        #expect(windows.isShowing(prompt))
        let window = try #require(open.first)
        #expect(window.standardWindowButton(.closeButton)?.isHidden == true, "questions have no window buttons")
        windows.close(prompt)
        #expect(!windows.isShowing(prompt))
        #expect(!window.isVisible)
    }
}

@Suite struct ClipboardTests {
    let categories = DownloadCategory.defaults(downloads: URL(filePath: "/tmp"))

    @Test(arguments: ["https://files.example.org/a.zip", " http://files.example.org/x/song.FLAC?key=1\n"])
    func offersDownloads(text: String) async {
        #expect(await ClipboardWatcher.downloadURL(in: text, categories: categories) != nil)
    }

    @Test(arguments: ["https://example.org/", "https://example.org/page.html", "see https://example.org/a.zip", "a.zip",
                      "file:///tmp/a.zip", "ftp://example.org/a.zip", ""])
    func leavesTheRestAlone(text: String) async {
        #expect(await ClipboardWatcher.downloadURL(in: text, categories: categories) == nil)
    }
}

@MainActor
@Suite struct SystemTests {
    @Test func downloadedFilesAreMarkedForGatekeeper() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).txt")
        try Data("hello".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        MacSystemServices().markAsDownloaded(
            file, from: URL(string: "https://me:secret@files.example.org/a.txt")!, page: URL(string: "https://example.org/"))
        let marks = try #require(try file.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties)
        #expect(marks[kLSQuarantineAgentNameKey as String] as? String == AppIdentity.displayName)
    }

    @Test func loginsInAURLAreNotStoredInTheFile() {
        let url = URL(string: "https://me:secret@files.example.org/a.txt?b=1")!
        #expect(MacSystemServices.withoutLogin(url).absoluteString == "https://files.example.org/a.txt?b=1")
    }

    @Test func freeSpaceIsKnownForAFolderThatDoesNotExistYet() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID())/a/b", isDirectory: true)
        #expect(try #require(MacSystemServices().freeSpace(at: folder)) > 0)
    }

    @Test func keychainKeepsReplacesAndForgetsAPassword() throws {
        let store = KeychainStore(service: AppIdentity.bundleIdentifier + ".tests"), id = UUID()
        defer { try? store.setPassword(nil, for: id) }
        #expect(try store.password(for: id) == nil)
        try store.setPassword("first", for: id)
        try store.setPassword("second", for: id)
        #expect(try store.password(for: id) == "second")
        try store.setPassword(nil, for: id)
        #expect(try store.password(for: id) == nil)
    }
}
        // Other tests may have windows of their own.
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
