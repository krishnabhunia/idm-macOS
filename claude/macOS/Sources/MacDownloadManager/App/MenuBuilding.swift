import AppKit
import DownloadCore

/// Runs a closure for a menu item. The item keeps it alive through `representedObject`.
@MainActor
private final class MenuAction: NSObject, NSMenuItemValidation {
    let isEnabled: () -> Bool
    let run: () -> Void

    init(isEnabled: @escaping () -> Bool, run: @escaping () -> Void) {
        self.isEnabled = isEnabled
        self.run = run
    }

    @objc func choose(_ sender: Any?) { run() }
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { isEnabled() }
}

@MainActor
extension NSMenu {
    /// Adds an item that runs `run`. `isEnabled` is asked each time the menu opens.
    @discardableResult
    func add(_ title: String, key: String = "", modifiers: NSEvent.ModifierFlags = .command,
             isEnabled: @escaping () -> Bool = { true }, run: @escaping () -> Void) -> NSMenuItem {
        let action = MenuAction(isEnabled: isEnabled, run: run)
        let item = NSMenuItem(title: title, action: #selector(MenuAction.choose(_:)), keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = action
        item.representedObject = action
        addItem(item)
        return item
    }

    /// Adds an item that AppKit or the focused view handles.
    @discardableResult
    func add(_ title: String, _ action: Selector, key: String = "", modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        addItem(item)
        return item
    }
}

/// "Start queue" and "Stop queue" in the toolbar and in the menu bar (board B12). Filled each time it opens.
@MainActor
final class QueueMenu: NSObject, NSMenuDelegate {
    enum Kind { case start, stop }
    let menu = NSMenu()
    private let kind: Kind
    private let model: AppModel

    init(_ kind: Kind, model: AppModel) {
        self.kind = kind
        self.model = model
        super.init()
        menu.delegate = self
        menuNeedsUpdate(menu)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for queue in model.manager.queues {
            let count = model.fileCount(inQueue: queue.id), isStart = kind == .start
            let item = menu.add(queue.name, isEnabled: { isStart != queue.isRunning }) { [model] in
                if isStart { model.manager.startQueue(queue.id) } else { model.manager.stopQueue(queue.id) }
            }
            item.badge = NSMenuItemBadge(string: isStart ? MainText.startDetail(queue, files: count) : MainText.stopDetail(queue, files: count))
        }
    }
}
