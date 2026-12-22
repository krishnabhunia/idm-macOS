import AppKit
import DownloadCore
import os

/// Builds the app from its parts, and connects it to macOS: launch, quit, wake, login item and the one-second clock.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model: AppModel
    private let windows: WindowManager
    private let mainMenu: MainMenu
    private let clipboard = ClipboardWatcher()
    private var clock: Timer?
    private var clockActivity: (any NSObjectProtocol)?
    private var observers: [StateObserver] = []
    private var shutdown: Task<Void, Never>?
    private var isReadyToQuit = false

    private var manager: DownloadManager { model.manager }

    override init() {
        let limiter = SpeedLimiter()
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
        let credentials = KeychainStore(), proxy = ProxySource(credentials: credentials)
        let manager = DownloadManager(.init(
            folder: AppIdentity.supportFolder,
            downloadsFolder: downloads,
            transfer: HTTPTransfer(limiter: limiter),
            media: MediaFetcher(limiter: limiter, joiners: [AVFoundationJoiner(), FFmpegJoiner()], proxy: { await proxy.current() }),
            limiter: limiter,
            credentials: credentials,
            system: MacSystemServices()))
        proxy.manager = manager
        let model = AppModel(manager: manager, browsers: BrowserConnections())
        let windows = WindowManager(model: model)
        model.windows = windows
        self.model = model
        self.windows = windows
        mainMenu = MainMenu(model: model, windows: windows)
        super.init()
    }

    // MARK: Launch

    func applicationWillFinishLaunching(_ notification: Notification) {
        mainMenu.install()
        Notifier.shared.start { [weak self] id in
            guard let self else { return }
            windows.showMainWindow()
            model.show(id)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let staysInBackground = LoginItem.openedTheApp
        Task {
            await manager.start()
            startBrowsers()
            startClock()
            observe()
            if !staysInBackground { windows.showMainWindow() }
        }
    }

    private func startBrowsers() {
        do {
            try model.browsers.start(manager: manager) { [weak self] links in self?.model.open(.linkList(.browser(links))) }
        } catch {
            Logger(subsystem: AppIdentity.bundleIdentifier, category: "browsers")
                .error("Couldn't listen for browsers: \(error.localizedDescription, privacy: .public)")
        }
        if model.browsers.needsRepair { model.open(.appMoved) }
    }

    /// Schedules, retries and countdowns must stay on time with no window open, so macOS may not slow the app down.
    /// This does not keep the Mac awake.
    private func startClock() {
        clockActivity = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep, reason: "Following the download schedule")
        let clock = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        clock.tolerance = 0.1
        RunLoop.main.add(clock, forMode: .common)
        self.clock = clock
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(macDidWake), name: NSWorkspace.didWakeNotification, object: nil)
    }

    private func tick() {
        manager.tick()
        if let url = clipboard.newURL(isOn: manager.settings.watchesClipboard, categories: manager.categories) {
            model.add([url], origin: .clipboard)
        }
    }

    @objc private func macDidWake(_ notification: Notification) { manager.tick() }

    private func observe() {
        observers = [
            StateObserver { [model] in try? LoginItem.set(model.manager.settings.opensAtLogin) },
            StateObserver { [model, windows] in
                // Changes every second. The window opens only once, so it doesn't keep jumping to the front.
                if model.manager.countdown == nil {
                    model.close(.countdown)
                } else if !windows.isShowing(.countdown) {
                    model.open(.countdown)
                }
            },
        ]
    }

    // MARK: Windows and quitting

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        windows.showMainWindow()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if isReadyToQuit { return .terminateNow }
        if shutdown == nil, model.mustAskBeforeQuitting {
            // Quitting from the Dock or at log-out does not bring the app to the front.
            sender.activate()
            model.open(.confirmPauseAndQuit)
            return .terminateCancel
        }
        // A number or a password that is still being typed is saved when its field is left, a moment after this.
        for window in sender.windows { window.makeFirstResponder(nil) }
        let shutdown = shutdown ?? Task {
            try? await Task.sleep(for: .milliseconds(100))
            await manager.shutdown()
            model.browsers.stop()
            isReadyToQuit = true
        }
        self.shutdown = shutdown
        // `.terminateLater` blocks its caller. A caller that is itself a main actor task would keep the shutdown from ever
        // running, so the app says no and quits again when it is ready. Only macOS, when it quits the app from the Dock or
        // at log-out, needs the promise of `.terminateLater`, and its Apple event never comes from a task.
        let isAskedByMacOS = NSAppleEventManager.shared().currentAppleEvent != nil
        Task {
            await shutdown.value
            if isAskedByMacOS { sender.reply(toApplicationShouldTerminate: true) } else { sender.terminate(nil) }
        }
        return isAskedByMacOS ? .terminateLater : .terminateCancel
    }
}

/// Media is inspected with the proxy of the settings. The fetcher is made before the manager that holds them.
@MainActor
private final class ProxySource {
    weak var manager: DownloadManager?
    private let credentials: any CredentialStore

    init(credentials: any CredentialStore) { self.credentials = credentials }

    func current() -> (ProxySettings, String?) {
        (manager?.settings.proxy ?? ProxySettings(), try? credentials.password(for: ProxySettings.passwordID))
    }
}
