import AppKit
import DownloadCore
import Foundation
import Observation

/// The state of each browser, shown in Settings > Browsers and in the "Connect a browser" windows.
@MainActor
@Observable
final class BrowserConnections {
    enum Status: Hashable {
        case connected
        /// The extension connected before, but not since this browser was last started.
        case turnedOff
        case notSetUp
        /// The browser is not on this Mac.
        case notInstalled
        /// Safari.
        case notAvailable
    }
    struct Checks: Hashable {
        var installed = false
        var allowedOnAllSites = false
        var connected = false
    }

    enum SetupError: LocalizedError {
        case helperMissing, extensionMissing
        var errorDescription: String? {
            switch self {
            case .helperMissing: "This copy of the app has no browser helper. Build the app again."
            case .extensionMissing: "This copy of the app has no browser extension. Build the app again."
            }
        }
    }

    /// What the last `hello` from a browser said.
    private struct Record: Codable {
        var allowedOnAllSites: Bool
    }
    private struct TestDownload {
        let url: URL
        var hasArrived = false
    }

    private static let recordsKey = "browserRecords"
    /// The extension looks for the app twice a minute.
    private static let secondsToConnect: Double = 40

    /// By the browser's name, like everything that comes from the extension.
    private var records: [String: Record] {
        didSet { defaults.set(try? JSONEncoder().encode(records), forKey: Self.recordsKey) }
    }
    private var clients: [BridgeServer.ClientID: String] = [:]
    private var runningSince: [BrowserKind: Date] = [:]
    /// Moves on when the time a browser has to connect is over, so that `status` is worked out again.
    private var now = Date()
    /// True when the app is no longer where the helper files say it is (board B14, "The app was moved").
    private(set) var needsRepair = false

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let launched = Date()
    @ObservationIgnored private var manager: DownloadManager?
    @ObservationIgnored private var onLinks: ((LinkList) -> Void)?
    @ObservationIgnored private var server: BridgeServer?
    @ObservationIgnored private var listener: Task<Void, Never>?
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private var sentRules: CaptureRules?
    @ObservationIgnored private var test: TestDownload?
    /// Downloads for a browser that has been closed since. Sent when it is back.
    @ObservationIgnored private var waitingReturns: [String: [URL]] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        records = defaults.data(forKey: Self.recordsKey).flatMap { try? JSONDecoder().decode([String: Record].self, from: $0) } ?? [:]
    }

    // MARK: State

    func status(of browser: BrowserKind) -> Status {
        if browser == .safari { return .notAvailable }
        guard application(for: browser) != nil else { return .notInstalled }
        if client(of: browser.rawValue) != nil { return .connected }
        guard records[browser.rawValue] != nil else { return .notSetUp }
        // A closed browser, or one that has just started, is not a problem.
        guard let started = runningSince[browser] else { return .connected }
        return now.timeIntervalSince(max(started, launched)) < Self.secondsToConnect ? .connected : .turnedOff
    }

    /// The three ticks on board B14.
    func checks(for browser: BrowserKind) -> Checks {
        let record = records[browser.rawValue]
        return Checks(installed: record != nil, allowedOnAllSites: record?.allowedOnAllSites ?? false,
                      connected: client(of: browser.rawValue) != nil)
    }

    private func client(of browser: String) -> BridgeServer.ClientID? { clients.first { $0.value == browser }?.key }

    private func application(for browser: BrowserKind) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.bundleIdentifier)
    }

    private func updateRunningBrowsers() {
        runningSince = [:]
        for browser in BrowserKind.allCases {
            if let running = NSRunningApplication.runningApplications(withBundleIdentifier: browser.bundleIdentifier).first {
                runningSince[browser] = running.launchDate ?? launched
            }
        }
        now = Date()
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.secondsToConnect + 1))
            self?.now = Date()
        }
    }

    // MARK: Set-up

    /// Writes the browser's helper file, so its extension can reach the app. Called when a "Connect" window opens.
    func prepare(_ browser: BrowserKind) throws {
        guard let folder = browser.manifestFolder, let family = browser.family else { return }
        guard FileManager.default.isExecutableFile(atPath: helper.path) else { throw SetupError.helperMissing }
        try HostManifest(helper: helper, family: family).write(to: folder)
        if family == .chromium { try refreshChromiumExtension() }
        needsRepair = findsOldPath()
    }

    /// chrome://extensions and the like.
    func openExtensionsPage(of browser: BrowserKind) {
        guard let page = browser.extensionsPage else { return }
        open(page, in: browser)
    }

    /// Shows the unpacked extension folder in Finder.
    func revealExtensionFolder(for browser: BrowserKind) {
        if browser == .firefox {
            NSWorkspace.shared.activateFileViewerSelecting([signedFirefoxExtension ?? bundledExtensions.appendingPathComponent("firefox")])
        } else {
            try? refreshChromiumExtension()
            NSWorkspace.shared.activateFileViewerSelecting([chromiumExtension])
        }
    }

    /// Opens the Mozilla-signed file in Firefox. False when this build has none: it must be signed first.
    func installInFirefox() -> Bool {
        guard let file = signedFirefoxExtension, application(for: .firefox) != nil else { return false }
        open(file, in: .firefox)
        return true
    }

    var hasSignedFirefoxExtension: Bool { signedFirefoxExtension != nil }

    /// Asks the extension to start a small download through the app. True when it arrived.
    func sendTestDownload(from browser: BrowserKind) async -> Bool {
        guard test == nil, let server, let client = client(of: browser.rawValue), let file = try? TestFileServer() else { return false }
        test = TestDownload(url: file.url)
        defer {
            file.stop()
            test = nil
        }
        server.send(.testDownload(url: file.url), to: client)
        let deadline = Date(timeIntervalSinceNow: 15)
        while test?.hasArrived == false, Date() < deadline, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
        return test?.hasArrived == true
    }

    /// Writes the app's new place into every helper file that exists.
    func repair() throws {
        for browser in BrowserKind.allCases {
            if let folder = browser.manifestFolder, HostManifest(in: folder) != nil { try prepare(browser) }
        }
        needsRepair = findsOldPath()
    }

    private func findsOldPath() -> Bool {
        guard FileManager.default.isExecutableFile(atPath: helper.path) else { return false }
        let path = helper.standardizedFileURL.path
        return BrowserKind.allCases.contains { browser in
            browser.manifestFolder.flatMap { HostManifest(in: $0) }.map { $0.path != path } ?? false
        }
    }

    private var helper: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/NativeMessagingHost") }
    private var bundledExtensions: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/BrowserExtension") }
    private var ownExtensions: URL { AppIdentity.supportFolder.appendingPathComponent("BrowserExtension") }
    /// The browser loads the extension from here at every start, so this folder must outlive updates and moves of the app.
    private var chromiumExtension: URL { ownExtensions.appendingPathComponent("chromium") }

    /// The file may be part of the app, or put next to the Chromium folder later, without building the app again.
    private var signedFirefoxExtension: URL? {
        [ownExtensions, bundledExtensions].map { $0.appendingPathComponent("firefox-signed.xpi") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    private func refreshChromiumExtension() throws {
        let files = FileManager.default
        let bundled = bundledExtensions.appendingPathComponent("chromium")
        guard files.fileExists(atPath: bundled.path) else { throw SetupError.extensionMissing }
        guard !files.contentsEqual(atPath: bundled.path, andPath: chromiumExtension.path) else { return }
        try files.createDirectory(at: ownExtensions, withIntermediateDirectories: true)
        let copy = ownExtensions.appendingPathComponent("chromium-\(UUID().uuidString)")
        try files.copyItem(at: bundled, to: copy)
        if files.fileExists(atPath: chromiumExtension.path) {
            _ = try files.replaceItemAt(chromiumExtension, withItemAt: copy)
        } else {
            try files.moveItem(at: copy, to: chromiumExtension)
        }
    }

    private func open(_ url: URL, in browser: BrowserKind) {
        guard let application = application(for: browser) else { return }
        NSWorkspace.shared.open([url], withApplicationAt: application, configuration: NSWorkspace.OpenConfiguration())
    }

    // MARK: Connection

    /// Starts listening for the browser helper. Called once at launch.
    func start(manager: DownloadManager, onLinks: @escaping (LinkList) -> Void) throws {
        self.manager = manager
        self.onLinks = onLinks
        updateRunningBrowsers()
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateRunningBrowsers() }
            })
        }
        if FileManager.default.fileExists(atPath: chromiumExtension.path) { try? refreshChromiumExtension() }
        needsRepair = findsOldPath()

        let server = try BridgeServer(socketURL: AppIdentity.bridgeSocketURL)
        self.server = server
        listener = Task { [weak self] in
            for await event in server.events { self?.handle(event) }
        }
        sendRulesWhenTheyChange()
    }

    func stop() {
        listener?.cancel()
        listener = nil
        server?.stop()
        server = nil
        clients = [:]
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observers = []
    }

    /// "Let the browser download it".
    func returnToBrowser(_ url: URL, browser: String) {
        if let server, let client = client(of: browser) {
            server.send(.returnToBrowser(url: url), to: client)
        } else if let kind = BrowserKind(rawValue: browser), let application = application(for: kind) {
            // Opening the URL there would only bring it back here, so the extension has to be told first.
            waitingReturns[browser, default: []].append(url)
            NSWorkspace.shared.openApplication(at: application, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    private func sendRulesWhenTheyChange() {
        guard let manager, server != nil else { return }
        let rules = withObservationTracking {
            manager.captureRules
        } onChange: { [weak self] in
            // Called before the change; the new value can be read one step later.
            Task { @MainActor in self?.sendRulesWhenTheyChange() }
        }
        if let sentRules, sentRules != rules { server?.sendToAll(.settings(id: nil, rules)) }
        sentRules = rules
    }

    private func handle(_ event: BridgeServer.Event) {
        switch event {
        case .message(let message, let client): handle(message, from: client)
        case .disconnected(let client): clients[client] = nil
        }
    }

    private func handle(_ message: BrowserMessage, from client: BridgeServer.ClientID) {
        guard let manager, let server else { return }
        let browser = clients[client] ?? "the browser"
        switch message {
        case .hello(let id, let browser, _, let allowedOnAllSites):
            clients[client] = browser
            records[browser] = Record(allowedOnAllSites: allowedOnAllSites)
            server.send(.settings(id: id, manager.captureRules), to: client)
            for url in waitingReturns.removeValue(forKey: browser) ?? [] { server.send(.returnToBrowser(url: url), to: client) }

        case .download(let id, let download):
            if let test, test.url == download.url {
                self.test?.hasArrived = true
                server.send(.accepted(id: id), to: client)
                return
            }
            Task {
                let reason = await manager.offer(download, browser: browser)
                server.send(reason.map { .declined(id: id, reason: $0) } ?? .accepted(id: id), to: client)
            }

        case .links(let id, let list):
            onLinks?(list)
            server.send(.accepted(id: id), to: client)

        case .media(let id, let report):
            Task {
                let media = await manager.report(report)
                server.send(media.map { .mediaFound(id: id, $0) } ?? .declined(id: id, reason: .leftToBrowser), to: client)
            }

        case .downloadMedia(let id, let mediaID, let variantID):
            // After a restart or "Clear list" the app no longer knows the media. The extension then reports it again.
            guard manager.foundMedia.contains(where: { $0.id == mediaID && $0.variants.contains { $0.id == variantID } }) else {
                server.send(.declined(id: id, reason: .invalidMessage), to: client)
                return
            }
            server.send(.accepted(id: id), to: client)
            Task { await manager.proposeMedia(mediaID, variantID: variantID) }

        case .ping(let id):
            server.send(.pong(id: id, appVersion: AppIdentity.version), to: client)
        }
    }
}

/// Where each browser keeps things.
private extension BrowserKind {
    var bundleIdentifier: String {
        switch self {
        case .chrome: "com.google.Chrome"
        case .edge: "com.microsoft.edgemac"
        case .brave: "com.brave.Browser"
        case .firefox: "org.mozilla.firefox"
        case .safari: "com.apple.Safari"
        }
    }

    var family: HostManifest.Family? {
        switch self {
        case .chrome, .edge, .brave: .chromium
        case .firefox: .firefox
        case .safari: nil
        }
    }

    var extensionsPage: URL? {
        switch self {
        case .chrome: URL(string: "chrome://extensions")
        case .edge: URL(string: "edge://extensions")
        case .brave: URL(string: "brave://extensions")
        case .firefox: URL(string: "about:addons")
        case .safari: nil
        }
    }

    /// The browser looks for helper files here.
    var manifestFolder: URL? {
        let folder: String? = switch self {
        case .chrome, .brave: "Google/Chrome" // Brave reads Chrome's folder.
        case .edge: "Microsoft Edge"
        case .firefox: "Mozilla"
        case .safari: nil
        }
        return folder.map {
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/\($0)/NativeMessagingHosts")
        }
    }
}

func todo(_ name: String = #function) -> Never { fatalError("Not written yet: \(name)") }
