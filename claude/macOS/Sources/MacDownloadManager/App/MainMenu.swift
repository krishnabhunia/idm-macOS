import AppKit
import DownloadCore

/// The menu bar.
@MainActor
final class MainMenu {
    private let model: AppModel
    private let windows: WindowManager
    private let startQueue: QueueMenu
    private let stopQueue: QueueMenu

    init(model: AppModel, windows: WindowManager) {
        self.model = model
        self.windows = windows
        startQueue = QueueMenu(.start, model: model)
        stopQueue = QueueMenu(.stop, model: model)
    }

    func install() {
        let bar = NSMenu()
        let windowMenu = self.windowMenu(), servicesMenu = NSMenu(title: "Services")
        for menu in [appMenu(services: servicesMenu), fileMenu(), editMenu(), viewMenu(), downloadsMenu(), queuesMenu(), windowMenu] {
            let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
            item.submenu = menu
            bar.addItem(item)
        }
        NSApp.mainMenu = bar
        NSApp.servicesMenu = servicesMenu
        NSApp.windowsMenu = windowMenu
    }

    private func appMenu(services: NSMenu) -> NSMenu {
        let name = AppIdentity.displayName, menu = NSMenu(title: name)
        menu.add("About \(name)", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
        menu.addItem(.separator())
        menu.add("Settings…", key: ",") { [model] in model.showSettings() }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Services", action: nil, keyEquivalent: "").submenu = services
        menu.addItem(.separator())
        menu.add("Hide \(name)", #selector(NSApplication.hide(_:)), key: "h")
        menu.add("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), key: "h", modifiers: [.command, .option])
        menu.add("Show All", #selector(NSApplication.unhideAllApplications(_:)))
        menu.addItem(.separator())
        menu.add("Quit \(name)", #selector(NSApplication.terminate(_:)), key: "q")
        return menu
    }

    private func fileMenu() -> NSMenu {
        let menu = NSMenu(title: "File")
        menu.add("Add URL…", key: "n") { [model] in model.open(.addURL) }
        menu.add("Numbered URLs…", key: "n", modifiers: [.command, .shift]) { [model] in model.open(.numberedURLs) }
        menu.add("Links from the clipboard…", key: "v", modifiers: [.command, .shift]) { [model] in model.open(.linkList(.clipboard)) }
        menu.addItem(.separator())
        menu.add("Close", #selector(NSWindow.performClose(_:)), key: "w")
        return menu
    }

    private func editMenu() -> NSMenu {
        let menu = NSMenu(title: "Edit")
        // The names of the undo actions: AppKit finds them in the focused text field.
        menu.add("Undo", Selector(("undo:")), key: "z")
        menu.add("Redo", Selector(("redo:")), key: "z", modifiers: [.command, .shift])
        menu.addItem(.separator())
        menu.add("Cut", #selector(NSText.cut(_:)), key: "x")
        // In the list of downloads these two work with URLs. Everywhere else they are the usual commands.
        addTextCommand("Copy", #selector(NSText.copy(_:)), key: "c", to: menu,
                       isEnabledInList: { [model] in !model.selection.isEmpty }) { [model] in model.copyURLs(model.selection) }
        addTextCommand("Paste", #selector(NSText.paste(_:)), key: "v", to: menu,
                       isEnabledInList: { true }) { [model] in model.pasteURLs() }
        menu.add("Select All", #selector(NSText.selectAll(_:)), key: "a")
        menu.addItem(.separator())
        menu.add("Find", key: "f") { [windows] in windows.focusSearch() }
        return menu
    }

    private func addTextCommand(_ title: String, _ action: Selector, key: String, to menu: NSMenu,
                                isEnabledInList: @escaping () -> Bool, inList: @escaping () -> Void) {
        menu.add(title, key: key, isEnabled: { [windows] in
            windows.isListActive ? isEnabledInList() : NSApp.target(forAction: action, to: nil, from: nil) != nil
        }, run: { [windows] in
            if windows.isListActive { inList() } else { NSApp.sendAction(action, to: nil, from: nil) }
        })
    }

    private func viewMenu() -> NSMenu {
        let menu = NSMenu(title: "View")
        menu.add("Show Toolbar", #selector(NSWindow.toggleToolbarShown(_:)), key: "t", modifiers: [.command, .option])
        menu.add("Customize Toolbar…", #selector(NSWindow.runToolbarCustomizationPalette(_:)))
        menu.addItem(.separator())
        menu.add("Media found") { [model] in model.open(.mediaFound) }
        menu.addItem(.separator())
        menu.add("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), key: "f", modifiers: [.command, .control])
        return menu
    }

    /// The commands of the right-click menu (board B1), for the selected downloads.
    private func downloadsMenu() -> NSMenu {
        let menu = NSMenu(title: "Downloads")
        func add(_ title: String, key: String = "", when isEnabled: @escaping ([DownloadItem]) -> Bool,
                 run: @escaping (AppModel, [DownloadItem]) -> Void) {
            menu.add(title, key: key, isEnabled: { [model, windows] in
                // Text fields and other windows keep these keys for themselves.
                windows.isListActive && !model.selection.isEmpty && isEnabled(model.selectedItems)
            }, run: { [model] in run(model, model.selectedItems) })
        }
        let unfinished = { (items: [DownloadItem]) in items.count == 1 && !items[0].state.isFinished }

        add("Open", when: { $0.contains(where: \.state.isFinished) }) { model, _ in model.openDownloads(model.selection) }
        add("Show in Finder", key: "r", when: { !$0.isEmpty }) { $0.showInFinder($1) }
        menu.addItem(.separator())
        add("Resume", when: { $0.contains(where: \.state.canBeResumed) }) { model, _ in model.resumeFiles(model.selection) }
        add("Pause", when: { $0.contains(where: \.state.canBePaused) }) { model, _ in model.pauseFiles(model.selection) }
        add("Refresh URL…", when: { $0.count == 1 && $0[0].canRefreshURL }) { $0.open(.urlExpired($1[0].id)) }
        add("Restart from the beginning…", when: unfinished) { $0.open(.confirmRestart($1[0].id)) }
        menu.addItem(.separator())
        add("Limit speed…", when: unfinished) { $0.limitSpeed($1[0].id) }
        add("Copy URL", when: { !$0.isEmpty }) { model, _ in model.copyURLs(model.selection) }
        add("Get Info", key: "i", when: { $0.count == 1 }) { $0.open(.getInfo($1[0].id)) }
        menu.addItem(.separator())
        add("Remove…", key: "\u{8}", when: { !$0.isEmpty }) { model, _ in model.askToRemove(model.selection) }
        menu.add("Clear finished", isEnabled: { [model] in model.hasFinishedFiles }) { [model] in model.manager.clearFinished() }
        menu.addItem(.separator())
        menu.add("Pause all", key: "p", modifiers: [.command, .shift],
                 isEnabled: { [model] in model.canPauseAny }) { [model] in model.pauseAll() }
        menu.add("Speed limit…") { [model] in model.open(.speedLimit) }
        return menu
    }

    private func queuesMenu() -> NSMenu {
        let menu = NSMenu(title: "Queues")
        menu.add("Scheduler…", key: "s", modifiers: [.command, .shift]) { [model] in model.open(.scheduler) }
        menu.add("New queue…") { [model] in model.open(.editQueue(nil)) }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Start queue", action: nil, keyEquivalent: "").submenu = startQueue.menu
        menu.addItem(withTitle: "Stop queue", action: nil, keyEquivalent: "").submenu = stopQueue.menu
        return menu
    }

    private func windowMenu() -> NSMenu {
        let menu = NSMenu(title: "Window")
        menu.add("Minimize", #selector(NSWindow.performMiniaturize(_:)), key: "m")
        menu.add("Zoom", #selector(NSWindow.performZoom(_:)))
        menu.addItem(.separator())
        menu.add("Downloads", key: "0") { [windows] in windows.showMainWindow() }
        menu.addItem(.separator())
        menu.add("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))
        return menu
    }
}
