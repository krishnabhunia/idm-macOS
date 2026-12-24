import AppKit
import CoreServices
@testable import DownloadCore
import Observation
import Testing
@testable import MacDownloadManager

@MainActor
@Observable
private final class Counter { var value = 0 }

@MainActor
private final class WindowRecorder: WindowOpening {
    var opened: [Prompt] = []
    func open(_ prompt: Prompt) { opened.append(prompt) }
    func close(_ prompt: Prompt) {}
    func showMainWindow() {}
}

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
        #expect(Prompt.linkList(.browser(LinkList(page: nil, links: []))).title(model) == "Links")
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

    @Test func quittingAsksEveryTimeUntilItIsConfirmed() {
        let model = Samples.model()
        #expect(model.mustAskBeforeQuitting)
        #expect(model.mustAskBeforeQuitting, "asking again is not an answer")
        model.isQuitConfirmed = true
        #expect(!model.mustAskBeforeQuitting)
        #expect(!Samples.model(withFilesForWindows: false).mustAskBeforeQuitting, "these files can be resumed")
    }

    @Test func aQueueReportsOnlyWhatItsFilesHaveNotSaidThemselves() {
        let model = Samples.model(), windows = WindowRecorder()
        model.windows = windows
        let failed = Samples.report.rows[1]
        model.manager.onEvent?(.queueFinished(QueueReport(queueID: Samples.night, queueName: "Night queue", rows: [failed])))
        #expect(windows.opened.isEmpty)
        model.manager.onEvent?(.queueFinished(Samples.report))
        #expect(windows.opened == [.queueReport(Samples.report)])
    }

    @Test func finishedWindowFollowsTheDownloadThenSettings() {
        let model = Samples.model(), windows = WindowRecorder()
        model.windows = windows
        model.manager.settings.notifiesWhenFinished = false
        model.manager.settings.playsSound = false
        func opens(inSettings: Bool, forDownload: Bool?) -> Bool {
            model.manager.settings.showsFinishedWindow = inSettings
            model.manager.setCompletion(CompletionOptions(showWindow: forDownload), for: Samples.annualReport)
            windows.opened = []
            model.manager.onEvent?(.finished(Samples.annualReport))
            return windows.opened == [.finished(Samples.annualReport)]
        }
        #expect(opens(inSettings: true, forDownload: nil))
        #expect(!opens(inSettings: false, forDownload: nil))
        #expect(opens(inSettings: false, forDownload: true))
        #expect(!opens(inSettings: true, forDownload: false))
    }

    @Test func whatAFileOffersFollowsWhatItIs() throws {
        let manager = Samples.model().manager
        #expect(try #require(manager.item(Samples.dataset)).canRefreshURL)
        #expect(try !#require(manager.item(Samples.lecture8)).canRefreshURL, "a stream has more than one URL")
        #expect(try !#require(manager.item(Samples.annualReport)).canRefreshURL)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var item = DownloadItem(url: URL(string: "https://files.example.org/a.txt")!, fileName: "a.txt", folder: folder, state: .finished)
        #expect(!item.hasFile, "deleted in the Finder")
        try Data("hello".utf8).write(to: item.fileURL)
        #expect(item.hasFile)
        item.state = .paused
        #expect(!item.hasFile)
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
        // Other tests may have windows of their own.
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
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

    /// Cells are updated when rows are selected, hidden, changed or removed, and when the window closes.
    @Test func theListSurvivesChanges() async throws {
        _ = NSApplication.shared
        let model = Samples.model(withFilesForWindows: false)
        let controller = MainWindowController(model: model)
        let window = try #require(controller.window)
        window.setFrameAutosaveName("")
        window.orderFrontRegardless()
        let changes: [() -> Void] = [
            {},
            { model.selection = [Samples.dataset] },
            { model.selection = [Samples.sensors] },
            { model.manager.progress[Samples.ubuntu] = nil },
            { model.manager.items.removeAll { $0.id == Samples.sensors } },
            { model.sidebar = .finished },
            { model.sidebar = .all },
        ]
        for change in changes {
            change()
            try await Task.sleep(for: .milliseconds(100))
            window.layoutIfNeeded()
            window.displayIfNeeded()
        }
        #expect(window.isVisible)
        controller.close()
        try await Task.sleep(for: .milliseconds(100))
    }

    /// Views that size their own window ended the app on a screen without half points.
    @Test func aWindowGetsAWholeSizeFromTheApp() async throws {
        _ = NSApplication.shared
        for prompt in [Prompt.fileInfo(pending: Samples.pendingFile), .confirmRemove([Samples.dataset]), .status(Samples.ubuntu)] {
            let model = Samples.model(), windows = WindowManager(model: model)
            let before = Set(NSApp.windows.map(ObjectIdentifier.init))
            windows.open(prompt)
            let window = try #require(NSApp.windows.first { $0 is PromptWindow && !before.contains(ObjectIdentifier($0)) })
            #expect(window.contentViewController is PromptContent)
            for _ in 1...3 {
                try await Task.sleep(for: .milliseconds(50))
                window.layoutIfNeeded()
                let size = window.frame.size
                #expect(size.width > 300 && size.height > 100, "\(prompt): \(size)")
                #expect(size.width == size.width.rounded() && size.height == size.height.rounded(), "\(prompt): \(size)")
            }
            window.close()
            withExtendedLifetime(windows) {}
        }
    }

    /// The warning about sleep is one long sentence, which must not make the window as wide as itself.
    @Test func longTextDoesNotWidenTheScheduler() async throws {
        _ = NSApplication.shared
        let model = Samples.model(), windows = WindowManager(model: model)
        model.sidebar = .queue(Samples.night)
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        windows.open(.scheduler)
        let window = try #require(NSApp.windows.first { $0 is PromptWindow && !before.contains(ObjectIdentifier($0)) })
        try await Task.sleep(for: .milliseconds(200))
        #expect(window.frame.width <= 720, "\(window.frame)")
        window.close()
        withExtendedLifetime(windows) {}
    }

    @Test func sameURLAgainKeepsTheStepTheUserIsAt() {
        _ = NSApplication.shared
        let model = Samples.model(), windows = WindowManager(model: model)
        let login = Prompt.pendingLogin(pending: Samples.pendingFile), info = Prompt.fileInfo(pending: Samples.pendingFile)
        windows.open(login)
        windows.open(info)
        #expect(windows.isShowing(login))
        #expect(model.manager.pending.contains { $0.id == Samples.pendingFile })
        windows.close(login)
        windows.open(info)
        #expect(windows.isShowing(info))
        windows.close(info)
    }

    @Test func aClosedWindowLetsGoOfItsViews() async throws {
        _ = NSApplication.shared
        let model = Samples.model(), windows = WindowManager(model: model)
        let before = Set(NSApp.windows.map(ObjectIdentifier.init)), prompt = Prompt.getInfo(Samples.dataset)
        windows.open(prompt)
        let window = try #require(NSApp.windows.first { $0 is PromptWindow && !before.contains(ObjectIdentifier($0)) })
        windows.close(prompt)
        #expect(window.contentViewController != nil, "a button of the window may still be running its action")
        try await Task.sleep(for: .milliseconds(100))
        #expect(window.contentViewController == nil)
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
