import AppKit
import SwiftUI
import Testing
@testable import DownloadCore
@testable import MacDownloadManager

/// Draws every window in light and dark, to compare with the approved boards.
/// Runs only when `PICTURES_DIR` names the folder for the pictures.
@MainActor
@Suite(.serialized, .enabled(if: Pictures.folder != nil))
struct PictureTests {
    @Test(arguments: Pictures.Look.allCases)
    func mainWindow(look: Pictures.Look) async throws {
        let model = Samples.model(withFilesForWindows: false)
        model.selection = [Samples.dataset]
        try await draw(model, as: "B01-main", look)
        try await draw(Samples.emptyModel(), as: "B03-first-run", look)
        model.sidebar = .queue(Samples.night)
        try await draw(model, as: "B01-night-queue", look)
        model.sidebar = .all
        model.searchText = "nothing like this"
        try await draw(model, as: "B01-search-without-results", look)
        model.searchText = ""
        model.manager.settings.speed = SpeedLimits(isOn: true, limitsTotal: true, limitsEach: true, onlyBetween: true)
        try await draw(model, as: "B12-long-status-bar", look)
    }

    /// Pages that open only after a click.
    @Test(arguments: Pictures.Look.allCases)
    func otherPages(look: Pictures.Look) async throws {
        NSApplication.shared.appearance = look.appearance
        let model = Samples.model()
        let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 700, height: 510), styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = HostedContent(SchedulerView(tab: .files).environment(model))
        window.setContentSize(NSSize(width: 700, height: 510))
        window.orderFrontRegardless()
        try await Pictures.save(window, as: "B07-scheduler-files", look)
        window.close()

        let windows = WindowManager(model: model)
        model.statusTabRequest = Samples.ubuntu
        windows.open(.status(Samples.ubuntu))
        let status = try #require(NSApp.windows.last { $0 is PromptWindow && $0.isVisible })
        try await Pictures.save(status, as: "B05-status-speed", look)
        status.close()
        model.schedulerRequest = Samples.night
        windows.open(.scheduler)
        let scheduler = try #require(NSApp.windows.last { $0 is PromptWindow && $0.isVisible })
        try await Pictures.save(scheduler, as: "B07-scheduler-night", look)
        scheduler.close()
    }

    @Test(arguments: Pictures.Look.allCases)
    func prompts(look: Pictures.Look) async throws {
        for (name, prompt) in Self.prompts {
            // A new one each time: closing "Download file info" cancels its download, which another picture needs.
            let model = Samples.model()
            let windows = WindowManager(model: model)
            NSApplication.shared.appearance = look.appearance
            windows.open(prompt)
            let window = try #require(NSApp.windows.last { $0 is PromptWindow && $0.isVisible }, "\(name)")
            try await Pictures.save(window, as: name, look)
            // Not `windows.close`: a window may have changed its own prompt.
            window.close()
            withExtendedLifetime(windows) {}
        }
    }

    private func draw(_ model: AppModel, as name: String, _ look: Pictures.Look) async throws {
        NSApplication.shared.appearance = look.appearance
        let controller = MainWindowController(model: model)
        let window = try #require(controller.window)
        window.setFrameAutosaveName("")
        window.setFrame(NSRect(x: 60, y: 60, width: 1360, height: 720), display: true)
        window.orderFrontRegardless()
        try await Pictures.save(window, as: name, look)
        controller.close()
    }

    private static let prompts: [(String, Prompt)] = [
        ("B04-add-url", .addURL),
        ("B04-file-info", .fileInfo(pending: Samples.pendingFile)),
        ("B04-file-info-cannot-resume", .fileInfo(pending: Samples.pendingScans)),
        ("B04-duplicate", .duplicate(pending: Samples.pendingDuplicate)),
        ("B05-status", .status(Samples.ubuntu)),
        ("B05-status-stream", .status(Samples.lecture8)),
        ("B05-status-cannot-resume", .status(Samples.scans)),
        ("B06-finished", .finished(Samples.annualReport)),
        ("B06-url-expired", .urlExpired(Samples.dataset)),
        ("B06-cannot-resume", .cannotResume(Samples.wiki, newSize: 24_700_000_000)),
        ("B06-restart", .confirmRestart(Samples.wiki)),
        ("B06-countdown", .countdown),
        ("B07-scheduler", .scheduler),
        ("B08-numbered-urls", .numberedURLs),
        ("B08-links-clipboard", .linkList(.clipboard)),
        ("B08-links-browser", .linkList(.browser(Samples.links))),
        ("B10-speed-limit", .speedLimit),
        ("B10-media-found", .mediaFound),
        ("B11-general", .settings(.general)),
        ("B11-browsers", .settings(.browsers)),
        ("B11-categories", .settings(.categories)),
        ("B11-connection", .settings(.connection)),
        ("B11-proxy", .settings(.proxy)),
        ("B11-site-logins", .settings(.siteLogins)),
        ("B13-failed", .failed(Samples.tiles)),
        ("B13-login", .login(Samples.sensors)),
        ("B13-login-pending", .pendingLogin(pending: Samples.pendingFile)),
        ("B13-pause", .confirmPause([Samples.scans])),
        ("B13-pause-and-quit", .confirmPauseAndQuit),
        ("B13-remove-finished", .confirmRemove([Samples.annualReport])),
        ("B13-remove-unfinished", .confirmRemove([Samples.dataset])),
        ("B13-different-file", .differentFile(Samples.dataset, url: URL(string: "https://data.example.org/new.tar.gz")!, newSize: 3_400_000_000)),
        ("B13-queue-report", .queueReport(Samples.report)),
        ("B14-connect-chrome", .connect(.chrome)),
        ("B14-connect-firefox", .connect(.firefox)),
        ("B14-safari", .connect(.safari)),
        ("B14-app-moved", .appMoved),
        ("B15-get-info", .getInfo(Samples.dataset)),
        ("B15-new-category", .editCategory(nil)),
        ("B15-server-rule", .editServerRule(nil)),
        ("B15-new-login", .editLogin(nil)),
        ("B15-new-queue", .editQueue(nil)),
    ]
}

@MainActor
enum Pictures {
    enum Look: String, CaseIterable, Sendable {
        case light, dark
        var appearance: NSAppearance? { NSAppearance(named: self == .dark ? .darkAqua : .aqua) }
    }

    nonisolated static let folder = ProcessInfo.processInfo.environment["PICTURES_DIR"].map { URL(filePath: $0, directoryHint: .isDirectory) }

    /// Saves the whole window with its title bar.
    static func save(_ window: NSWindow, as name: String, _ look: Look) async throws {
        // Lets SwiftUI load its rows and run the first `task` of each view.
        try await Task.sleep(for: .milliseconds(400))
        window.layoutIfNeeded()
        window.displayIfNeeded()
        let view = try #require(window.contentView?.superview)
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        let folder = try #require(folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try png.write(to: folder.appendingPathComponent("\(name)-\(look.rawValue).png"))
    }
}
