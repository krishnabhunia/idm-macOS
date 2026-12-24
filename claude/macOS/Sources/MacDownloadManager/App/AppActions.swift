import AppKit
import DownloadCore

/// Actions shared by the toolbar, the menu bar, the right-click menus and the keyboard.
extension AppModel {
    func items(_ ids: Set<UUID>) -> [DownloadItem] { manager.items.filter { ids.contains($0.id) } }
    /// Only files that still exist: a selected download may have been removed.
    var selectedItems: [DownloadItem] { items(selection) }

    /// Selects one download in the list, whatever the list was showing.
    func show(_ id: UUID) {
        sidebar = .all
        searchText = ""
        selection = [id]
    }

    /// Finished files open. Others show the window that tells how they are doing.
    func openDownloads(_ ids: Set<UUID>) {
        for item in items(ids) {
            switch item.state {
            case .finished: openFile(item)
            case .urlExpired: open(.urlExpired(item.id))
            case .failed: open(.failed(item.id))
            default: open(.status(item.id))
            }
        }
    }

    func openFile(_ item: DownloadItem) {
        if item.hasFile {
            NSWorkspace.shared.open(item.fileURL)
        } else {
            showInFinder([item])
        }
    }

    /// Selects finished files. For the others, and for files that were moved away, opens the folder.
    func showInFinder(_ items: [DownloadItem]) {
        let files = items.map(\.fileURL).filter { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
        if !files.isEmpty {
            NSWorkspace.shared.activateFileViewerSelecting(files)
        } else if var folder = items.first?.folder {
            while !FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)), folder.pathComponents.count > 1 {
                folder.deleteLastPathComponent()
            }
            NSWorkspace.shared.open(folder)
        }
    }

    func resumeFiles(_ ids: Set<UUID>) {
        manager.resume(Set(items(ids).filter(\.state.canBeResumed).map(\.id)))
    }

    func pauseFiles(_ ids: Set<UUID>) {
        pause(Set(items(ids).filter(\.state.canBePaused).map(\.id)))
    }

    /// Space bar: pauses when something in the selection is running, else resumes.
    func pauseOrResume(_ ids: Set<UUID>) {
        if items(ids).contains(where: \.state.canBePaused) { pauseFiles(ids) } else { resumeFiles(ids) }
    }

    var canPauseAny: Bool { manager.items.contains(where: \.state.canBePaused) }
    var hasFinishedFiles: Bool { manager.items.contains(where: \.state.isFinished) }

    /// Opens the status window on its "Speed limit" tab.
    func limitSpeed(_ id: UUID) {
        statusTabRequest = id
        open(.status(id))
    }

    func copyURLs(_ ids: Set<UUID>) {
        ClipboardWatcher.copy(items(ids).map(\.url.absoluteString).joined(separator: "\n"))
    }

    /// One URL opens "Download file info". Several open the list of links.
    func add(_ urls: [URL], origin: PendingDownload.Origin = .typed) {
        let urls = urls.filter { ["http", "https"].contains($0.scheme?.lowercased() ?? "") }
        if urls.count > 1 {
            open(.linkList(.browser(LinkList(links: urls.map { .init(url: $0) }, selected: true))))
        } else if let url = urls.first {
            Task { await manager.propose(url, origin: origin) }
        }
    }

    /// Command-V in the list.
    func pasteURLs() {
        add(LinkExtractor.urls(in: NSPasteboard.general.string(forType: .string) ?? ""))
    }

    func showSettings() { open(.settings(settingsTab)) }

    /// Files a queue still has to download.
    func fileCount(inQueue id: UUID) -> Int { manager.items.count(where: SidebarItem.queue(id).contains) }
}

extension DownloadItem {
    /// Finished, and the file is still where it was saved.
    var hasFile: Bool { state.isFinished && FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)) }

    /// A stream is described by its playlist, so one new URL can't continue it.
    var canRefreshURL: Bool { !state.isFinished && media == nil }
}

extension DownloadState {
    var canBeResumed: Bool {
        switch self {
        case .paused, .notStarted, .failed, .retrying: true
        default: false
        }
    }

    var canBePaused: Bool {
        switch self {
        case .waiting, .retrying: true
        default: isActive
        }
    }
}
