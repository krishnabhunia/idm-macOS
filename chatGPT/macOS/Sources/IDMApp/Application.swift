import AppKit
import SwiftUI
import IDMBridgeProtocol

@main
@MainActor
final class Application: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var manager: Manager?
    private var window: NSWindow?

    static func main() {
        guard IDMRuntime.supports() else {
            FileHandle.standardError.write(Data("IDM requires macOS 27 or later.\n".utf8))
            return
        }
        let app = NSApplication.shared
        let delegate = Application()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            let model = try Manager()
            manager = model
            installMenus()
            let frame = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1400, height: 900)
            let size = NSSize(width: min(1650, frame.width - 36), height: min(910, frame.height - 70))
            let win = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                               styleMask: [.titled, .closable, .miniaturizable, .resizable],
                               backing: .buffered, defer: false)
            window = win
            win.title = "All downloads"
            win.delegate = self
            win.isReleasedWhenClosed = false
            win.contentMinSize = NSSize(width: 1070, height: 580)
            win.contentView = NSHostingView(rootView: DownloadsView(model: model))
            win.center()
            win.setFrameAutosaveName("IDMDownloads")
            model.bringForward = { [weak self] in self?.show() }
            model.begin()
            show()
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = "IDM couldn’t open your download library."
            alert.informativeText = "\(error.localizedDescription)\nYour existing history was left in place."
            alert.runModal()
            NSApp.terminate(nil)
        }
    }

    @objc private func show() {
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func newURL() {
        show()
        if manager?.tool == nil { manager?.review() }
    }

    @objc private func preferences() {
        show()
        if manager?.tool == nil { manager?.tool = .settings }
    }

    private func installMenus() {
        let bar = NSMenu()
        func menu(_ title: String) -> NSMenu {
            let item = NSMenuItem()
            let menu = NSMenu(title: title)
            bar.addItem(item)
            item.submenu = menu
            return menu
        }
        let app = menu("IDM")
        app.addItem(withTitle: "About IDM", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(withTitle: "Settings…", action: #selector(preferences), keyEquivalent: ",").target = self
        app.addItem(.separator())
        app.addItem(withTitle: "Hide IDM", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quit IDM", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let file = menu("File")
        file.addItem(withTitle: "Add URL…", action: #selector(newURL), keyEquivalent: "n").target = self
        file.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let edit = menu("Edit")
        for (title, selector, key) in [("Undo", "undo:", "z"), ("Cut", "cut:", "x"), ("Copy", "copy:", "c"),
                                       ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            edit.addItem(withTitle: title, action: NSSelectorFromString(selector), keyEquivalent: key)
        }
        let windows = menu("Window")
        windows.addItem(withTitle: "Downloads", action: #selector(show), keyEquivalent: "1").target = self
        windows.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        NSApp.windowsMenu = windows
        NSApp.mainMenu = bar
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if manager?.prompt != nil {
            manager?.dismissPrompt()
            return false
        }
        sender.orderOut(nil)
        return false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        manager?.shutdown()
    }
}
