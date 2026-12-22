import AppKit
import DownloadCore
import SwiftUI

/// Shows each prompt in its own window, and the main window.
@MainActor
final class WindowManager: NSObject, WindowOpening, NSWindowDelegate {
    @MainActor
    private final class Entry {
        var prompt: Prompt
        let window: PromptWindow
        var titleObserver: StateObserver?
        init(prompt: Prompt, window: PromptWindow) { self.prompt = prompt; self.window = window }
    }

    private let model: AppModel
    private var entries: [String: Entry] = [:]
    private lazy var mainWindow = MainWindowController(model: model)

    init(model: AppModel) { self.model = model }

    // MARK: Main window

    func showMainWindow() {
        mainWindow.window?.deminiaturize(nil)
        mainWindow.showWindow(nil)
        NSApp.activate()
    }

    func focusSearch() {
        showMainWindow()
        mainWindow.focusSearch()
    }

    /// True when keys such as Command-C belong to the list of downloads, not to a text field or another window.
    var isListActive: Bool {
        guard let window = mainWindow.window, window.isKeyWindow else { return false }
        return !(window.firstResponder is NSText)
    }

    // MARK: Prompts

    func isShowing(_ prompt: Prompt) -> Bool { entries[prompt.windowKey]?.prompt == prompt }

    func open(_ prompt: Prompt) {
        let key = prompt.windowKey
        guard let old = entries[key] else { return show(prompt, topLeft: nil) }
        // The windows about one new download close before the next one opens. When one is still open, it is the step the
        // user is at, also when the same URL arrives again.
        guard case .settings = prompt, old.prompt != prompt else {
            old.window.deminiaturize(nil)
            return bringToFront(old)
        }
        let corner = NSPoint(x: old.window.frame.minX, y: old.window.frame.maxY)
        old.window.close()
        show(prompt, topLeft: corner)
    }

    func close(_ prompt: Prompt) {
        if let entry = entries[prompt.windowKey], entry.prompt == prompt { entry.window.close() }
    }

    private func show(_ prompt: Prompt, topLeft: NSPoint?) {
        let window = PromptWindow(contentRect: .zero, styleMask: prompt.style.mask, backing: .buffered, defer: true)
        let entry = Entry(prompt: prompt, window: window)
        window.contentViewController = hostingController(for: entry)
        prompt.style.apply(to: window)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.delegate = self
        if let content = window.contentView { window.setContentSize(content.fittingSize) }
        window.setFrameTopLeftPoint(topLeft ?? freeCorner(for: window.frame.size))
        entries[prompt.windowKey] = entry
        entry.titleObserver = StateObserver { [weak self, weak entry] in
            guard let self, let entry else { return }
            let title = entry.prompt.title(model)
            if entry.window.title != title { entry.window.title = title }
        }
        bringToFront(entry)
    }

    private func hostingController(for entry: Entry) -> NSViewController {
        let view = PromptView(prompt: entry.prompt)
            .tint(Theme.accentFill)
            .environment(model)
            .environment(\.closePrompt, { [weak entry] in entry?.window.close() })
            .environment(\.setPromptTitle, { [weak self, weak entry] title in self?.rename(entry, to: title) })
        let controller = NSHostingController(rootView: view)
        controller.sizingOptions = [.minSize, .preferredContentSize, .maxSize]
        controller.sceneBridgingOptions = []
        if entry.prompt.style == .alert { controller.safeAreaRegions = [] }
        return controller
    }

    private func rename(_ entry: Entry?, to title: String) {
        guard let entry else { return }
        if case .settings = entry.prompt, let tab = SettingsTab(rawValue: title) {
            entry.prompt = .settings(tab)
            model.settingsTab = tab
        }
        entry.window.title = title
    }

    /// In the middle of the main window (or of the screen), a little lower right than windows that are already there.
    private func freeCorner(for size: NSSize) -> NSPoint {
        let main = mainWindow.window.flatMap { $0.isVisible ? $0 : nil }
        let screen = (main?.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let area = main?.frame ?? screen
        var corner = NSPoint(x: area.midX - size.width / 2, y: area.midY + size.height / 2)
        while entries.values.contains(where: { abs($0.window.frame.minX - corner.x) < 12 && abs($0.window.frame.maxY - corner.y) < 12 }) {
            corner.x += 24
            corner.y -= 24
        }
        corner.x = max(screen.minX, min(corner.x, screen.maxX - size.width))
        corner.y = min(screen.maxY, max(corner.y, screen.minY + size.height))
        return corner
    }

    private func bringToFront(_ entry: Entry) {
        let isTyping = NSApp.keyWindow?.firstResponder is NSText
        if NSApp.isActive, !(entry.prompt.comesByItself && isTyping) {
            entry.window.makeKeyAndOrderFront(nil)
        } else if entry.prompt.needsAnswerNow {
            // In front of the browser, but the browser keeps the keyboard.
            entry.window.orderFrontRegardless()
        } else {
            entry.window.orderFront(nil)
        }
    }

    // MARK: Closing with the close button, Command-W or Escape

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let entry = entries.values.first(where: { $0.window === sender }) else { return true }
        switch entry.prompt {
        case .fileInfo(let id), .duplicate(let id), .pendingLogin(let id):
            if model.manager.pending.contains(where: { $0.id == id }) { model.manager.discard(id) }
        case .countdown:
            model.manager.cancelFinishAction()
        default: break
        }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let key = entries.first(where: { $0.value.window === window })?.key else { return }
        entries[key] = nil
        // Saves what is still being typed.
        window.makeFirstResponder(nil)
        // Views tidy up when they disappear, and macOS may keep the views of a closed window. Later, because a button of
        // this window may still be running its action.
        Task { window.contentViewController = nil }
    }
}

final class PromptWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) {
        // Status and scheduler windows stay: they are looked at, not answered.
        guard !styleMask.contains(.resizable) else { return }
        if delegate?.windowShouldClose?(self) ?? true { close() }
    }
}

private extension Prompt {
    /// Opens because of something a download did, perhaps while the user is typing in another window.
    var comesByItself: Bool {
        switch self {
        case .status, .finished, .failed, .urlExpired, .cannotResume, .login, .queueReport: true
        default: false
        }
    }

    /// Asked for in another app (a browser, the clipboard, the Dock), or running out of time.
    var needsAnswerNow: Bool {
        switch self {
        case .fileInfo, .duplicate, .pendingLogin, .linkList(.browser), .countdown, .confirmPauseAndQuit: true
        default: false
        }
    }
}

private extension PromptStyle {
    var mask: NSWindow.StyleMask {
        switch self {
        case .window: [.titled, .closable, .miniaturizable, .resizable]
        case .dialog: [.titled, .closable]
        case .alert: [.titled, .fullSizeContentView]
        }
    }

    @MainActor func apply(to window: NSWindow) {
        if self != .window {
            window.standardWindowButton(.miniaturizeButton)?.isHidden = true
            window.standardWindowButton(.zoomButton)?.isHidden = true
        }
        if self == .alert {
            window.standardWindowButton(.closeButton)?.isHidden = true
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.isExcludedFromWindowsMenu = true
        }
    }
}
