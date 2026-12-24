import AppKit
import DownloadCore
import SwiftUI

/// The main window: title and search field on top, the toolbar under them, and `MainView` below (board B1).
@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate {
    private let model: AppModel
    private let searchField = NSSearchField()
    private let startQueue: QueueMenu
    private let stopQueue: QueueMenu
    private var observer: StateObserver?

    init(model: AppModel) {
        self.model = model
        startQueue = QueueMenu(.start, model: model)
        stopQueue = QueueMenu(.stop, model: model)
        let window = MainWindow(contentRect: NSRect(x: 0, y: 0, width: 1360, height: 720),
                                styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        super.init(window: window)

        window.contentViewController = HostedContent(MainView().tint(Theme.accentFill).environment(model))
        window.contentMinSize = MainView.smallestSize
        window.title = AppIdentity.displayName
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.collectionBehavior = [.fullScreenPrimary]
        window.delegate = self
        window.onKey = { [weak self] in self?.handleKey($0) ?? false }

        window.toolbarStyle = .expanded
        let toolbar = NSToolbar(identifier: "MainToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration = true
        window.toolbar = toolbar
        addSearchField(to: window)

        window.setContentSize(NSSize(width: 1360, height: 640))
        window.center()
        window.setFrameUsingName("MainWindow")
        window.setFrameAutosaveName("MainWindow")
        observer = StateObserver { [weak self] in self?.refresh() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    // MARK: Search

    private func addSearchField(to window: NSWindow) {
        searchField.placeholderString = "Search downloads"
        searchField.sendsSearchStringImmediately = true
        searchField.target = self
        searchField.action = #selector(search)
        searchField.translatesAutoresizingMaskIntoConstraints = false
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 224, height: 28))
        container.addSubview(searchField)
        NSLayoutConstraint.activate([
            searchField.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            searchField.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            searchField.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        ])
        let accessory = NSTitlebarAccessoryViewController()
        accessory.layoutAttribute = .right
        accessory.view = container
        window.addTitlebarAccessoryViewController(accessory)
    }

    func focusSearch() { window?.makeFirstResponder(searchField) }

    @objc private func search() { model.searchText = searchField.stringValue }

    // MARK: Keyboard

    /// Return opens the selected downloads. Space pauses or resumes them.
    private func handleKey(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]), !model.selection.isEmpty else { return false }
        switch event.charactersIgnoringModifiers {
        case "\r", "\u{3}": model.openDownloads(model.selection)
        case " ": model.pauseOrResume(model.selection)
        default: return false
        }
        return true
    }

    // MARK: Toolbar

    private func action(for button: ToolbarButton) -> Selector? {
        switch button {
        case .addURL: #selector(addURL)
        case .resume: #selector(resume)
        case .pause: #selector(pause)
        case .pauseAll: #selector(pauseAll)
        case .remove: #selector(remove)
        case .clearFinished: #selector(clearFinished)
        case .scheduler: #selector(openScheduler)
        case .mediaFound: #selector(openMediaFound)
        case .speedLimit: #selector(openSpeedLimit)
        case .settings: #selector(openSettings)
        case .startQueue, .stopQueue, .batch: nil
        }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        ToolbarButton.groups.enumerated().flatMap { index, group in
            (index == 0 ? [] : [Self.divider(index)]) + group.map(\.id)
        }
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        ToolbarButton.allCases.map(\.id) + (1..<ToolbarButton.groups.count).map(Self.divider) + [.space, .flexibleSpace]
    }

    private static let dividerPrefix = "divider"
    private static func divider(_ number: Int) -> NSToolbarItem.Identifier { .init("\(dividerPrefix)\(number)") }

    /// The thin line between two groups of buttons.
    private func dividerItem(_ identifier: NSToolbarItem.Identifier) -> NSToolbarItem {
        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        line.widthAnchor.constraint(equalToConstant: 1).isActive = true
        line.heightAnchor.constraint(equalToConstant: 32).isActive = true
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.view = line
        item.isBordered = false
        item.paletteLabel = "Divider"
        // For the » menu of a narrow window.
        item.menuFormRepresentation = .separator()
        return item
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if itemIdentifier.rawValue.hasPrefix(Self.dividerPrefix) { return dividerItem(itemIdentifier) }
        guard let kind = ToolbarButton(rawValue: itemIdentifier.rawValue) else { return nil }
        let item: NSToolbarItem
        if let menu = menu(for: kind) {
            let menuItem = NSMenuToolbarItem(itemIdentifier: itemIdentifier)
            menuItem.menu = menu
            menuItem.showsIndicator = true
            item = menuItem
        } else {
            item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.target = self
            item.action = action(for: kind)
        }
        item.label = kind.title
        item.paletteLabel = kind.title
        item.toolTip = kind.title
        item.isBordered = true
        // `refresh()` switches items on and off. AppKit would only look after a click or a key.
        item.autovalidates = false
        update(item, kind)
        return item
    }

    private func menu(for kind: ToolbarButton) -> NSMenu? {
        switch kind {
        case .startQueue: return startQueue.menu
        case .stopQueue: return stopQueue.menu
        case .batch:
            let menu = NSMenu()
            menu.add("Numbered URLs…") { [model] in model.open(.numberedURLs) }
            menu.add("Links from the clipboard…") { [model] in model.open(.linkList(.clipboard)) }
            return menu
        default: return nil
        }
    }

    /// Runs whenever something it reads has changed.
    private func refresh() {
        for item in window?.toolbar?.items ?? [] {
            if let kind = ToolbarButton(rawValue: item.itemIdentifier.rawValue) { update(item, kind) }
        }
        if searchField.stringValue != model.searchText { searchField.stringValue = model.searchText }
    }

    private func update(_ item: NSToolbarItem, _ kind: ToolbarButton) {
        let isOn = isEnabled(kind)
        if item.image == nil || item.isEnabled != isOn {
            item.image = Self.icon(kind.symbol, color: isOn ? NSColor(kind.color) : nil)
        }
        item.isEnabled = isOn
    }

    private func isEnabled(_ kind: ToolbarButton) -> Bool {
        switch kind {
        case .resume: model.selectedItems.contains(where: \.state.canBeResumed)
        case .pause: model.selectedItems.contains(where: \.state.canBePaused)
        case .pauseAll: model.canPauseAny
        case .remove: !model.selectedItems.isEmpty
        case .clearFinished: model.hasFinishedFiles
        case .startQueue, .stopQueue: model.manager.items.contains(where: SidebarItem.queues.contains)
        case .addURL, .scheduler, .batch, .mediaFound, .speedLimit, .settings: true
        }
    }

    /// Coloured while enabled, and an ordinary grey icon otherwise. The colour is chosen when the icon is drawn,
    /// so it follows light and dark mode. Both are drawn here, or the toolbar would show them in different sizes.
    private static func icon(_ symbol: String, color: NSColor?) -> NSImage? {
        let shape = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 19, weight: .regular))
        guard let shape else { return nil }
        let image = NSImage(size: shape.size, flipped: false) { @Sendable area in
            shape.draw(in: area)
            if let color {
                color.set()
                area.fill(using: .sourceAtop)
            }
            return true
        }
        image.isTemplate = color == nil
        return image
    }

    @objc private func addURL() { model.open(.addURL) }
    @objc private func resume() { model.resumeFiles(model.selection) }
    @objc private func pause() { model.pauseFiles(model.selection) }
    @objc private func pauseAll() { model.pauseAll() }
    @objc private func remove() { model.askToRemove(model.selection) }
    @objc private func clearFinished() { model.manager.clearFinished() }
    @objc private func openScheduler() { model.open(.scheduler) }
    @objc private func openMediaFound() { model.open(.mediaFound) }
    @objc private func openSpeedLimit() { model.open(.speedLimit) }
    @objc private func openSettings() { model.showSettings() }

    // MARK: Closing

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if model.manager.settings.keepsRunningWithoutWindow { return true }
        // Quitting may need a question first. The window stays until it is answered.
        NSApp.terminate(nil)
        return false
    }
}

/// Offers Return and Space to the app before the list uses them.
private final class MainWindow: NSWindow {
    var onKey: ((NSEvent) -> Bool)?

    override func sendEvent(_ event: NSEvent) {
        // The sidebar is a table too, and keeps its own keys.
        if event.type == .keyDown, let table = firstResponder as? NSTableView, table.effectiveStyle != .sourceList,
           onKey?(event) == true { return }
        super.sendEvent(event)
    }
}
