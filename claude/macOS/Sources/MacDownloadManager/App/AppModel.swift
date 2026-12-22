import DownloadCore
import Observation
import SwiftUI

/// What every view can reach: the download manager, the windows, and the state of the browser connections.
@MainActor
@Observable
final class AppModel {
    let manager: DownloadManager
    /// Opens and closes windows. Set by the app at launch; snapshot tests leave it empty.
    @ObservationIgnored var windows: (any WindowOpening)?
    let browsers: BrowserConnections

    // Main window
    var sidebar: SidebarItem = .all
    var selection: Set<UUID> = []
    var searchText = ""
    /// The settings tab shown last. "Settings" opens it again.
    @ObservationIgnored var settingsTab = SettingsTab.general

    /// The user chose "Quit anyway".
    @ObservationIgnored var isQuitConfirmed = false

    /// Download whose status window should open on its "Speed limit" tab. That window reads it once, then clears it.
    var statusTabRequest: UUID?
    /// Queue whose schedule the scheduler should show. It reads it once, then clears it.
    var schedulerRequest: UUID?

    init(manager: DownloadManager, browsers: BrowserConnections) {
        self.manager = manager
        self.browsers = browsers
        manager.onEvent = { [weak self] in self?.handle($0) }
    }

    func open(_ prompt: Prompt) { windows?.open(prompt) }
    func close(_ prompt: Prompt) { windows?.close(prompt) }

    // MARK: Actions that may need a question first

    /// Pauses, but asks first when servers cannot resume.
    func pause(_ ids: Set<UUID>) {
        if manager.bytesLostByPausing(ids) > 0 { open(.confirmPause(ids)) } else { manager.pause(ids) }
    }

    /// True when quitting would throw data away and the user has not agreed to that yet.
    var mustAskBeforeQuitting: Bool { !isQuitConfirmed && manager.bytesLostByPausing(Set(manager.items.map(\.id))) > 0 }

    func pauseAll() { pauseFiles(Set(manager.items.map(\.id))) }

    func askToRemove(_ ids: Set<UUID>) { if !ids.isEmpty { open(.confirmRemove(ids)) } }

    /// "64% ubuntu.iso", "About 39% lecture.mp4", or the name alone when the size is unknown.
    func statusTitle(_ id: UUID) -> String {
        guard let item = manager.item(id) else { return "Download" }
        guard let fraction = item.fraction(live: manager.progress[id]) else { return item.fileName }
        let percent = "\(Int(fraction * 100))%"
        return (item.sizeIsEstimate ? "About \(percent)" : percent) + " " + item.fileName
    }

    // MARK: Events

    private func handle(_ event: ManagerEvent) {
        let settings = manager.settings
        switch event {
        case .askAbout(let pending):
            open(pending.duplicateOf == nil ? .fileInfo(pending: pending.id) : .duplicate(pending: pending.id))
        case .started(let id):
            if settings.showsStatusWindow { open(.status(id)) }
        case .finished(let id):
            close(.status(id))
            guard let item = manager.item(id) else { return }
            if item.completion.showWindow ?? settings.showsFinishedWindow { open(.finished(id)) }
            if item.completion.notify ?? settings.notifiesWhenFinished { Notifier.shared.finished(item) }
            if item.completion.playSound ?? settings.playsSound { Notifier.shared.playSound() }
        case .failed(let id):
            if settings.notifiesWhenFailed, let item = manager.item(id) { Notifier.shared.failed(item) }
            open(.failed(id))
        case .urlExpired(let id):
            if settings.notifiesWhenFailed, let item = manager.item(id) { Notifier.shared.urlExpired(item) }
            open(.urlExpired(id))
        case .loginNeeded(let id):
            if settings.notifiesWhenFailed, let item = manager.item(id) { Notifier.shared.failed(item) }
            open(.login(id))
        case .cannotResume(let id, let newSize):
            if settings.notifiesWhenFailed, let item = manager.item(id) { Notifier.shared.cannotResume(item) }
            open(.cannotResume(id, newSize: newSize))
        case .queueFinished(let report):
            // A single file already has a window of its own, with the right buttons.
            if !report.failed.isEmpty, report.rows.count > 1 { open(.queueReport(report)) }
        case .links(let list): open(.linkList(.browser(list)))
        case .openFile(let url): NSWorkspace.shared.open(url)
        case .mediaFound: break
        }
    }
}

@MainActor
protocol WindowOpening: AnyObject {
    func open(_ prompt: Prompt)
    func close(_ prompt: Prompt)
    func showMainWindow()
}

enum SidebarItem: Hashable {
    case all, category(UUID), unfinished, finished, queues, queue(UUID)
}
