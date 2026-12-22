import Foundation

/// Files of unfinished downloads. They live in the app's own folder, or on the disk of the target folder when the startup disk is full.
extension DownloadManager {
    /// Hidden, next to where the finished file will be. Exists only while a download needs it.
    nonisolated static let hiddenPartsName = "." + AppIdentity.displayName

    var partsFolder: URL { dependencies.folder.appendingPathComponent("Parts", isDirectory: true) }
    func partsFolder(of id: UUID) -> URL { item(id)?.partsFolder ?? partsFolder }
    func partFile(_ id: UUID) -> URL { partsFolder(of: id).appendingPathComponent("\(id).part") }
    func workFolder(_ id: UUID) -> URL { partsFolder(of: id).appendingPathComponent("\(id)", isDirectory: true) }
    func mediaOutput(_ id: UUID) -> URL { partsFolder(of: id).appendingPathComponent("\(id)-joined") }

    func deleteParts(_ id: UUID, in folder: URL) {
        Self.deleteParts(id, in: folder)
        // Only works when it is empty.
        if folder != partsFolder { rmdir(folder.path) }
    }

    nonisolated private static func names(of id: UUID, in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix(id.uuidString) }
    }

    nonisolated private static func deleteParts(_ id: UUID, in folder: URL) {
        for name in names(of: id, in: folder) { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
    }

    /// Data that belongs to nothing in the list. After a damaged `state.json` it is kept aside, because the list may be incomplete.
    func clearLeftovers(keepsIn damaged: URL?) {
        let unfinished = Set(items.filter { !$0.state.isFinished && $0.partsFolder == nil }.map(\.id.uuidString))
        let files = FileManager.default
        for name in (try? files.contentsOfDirectory(atPath: partsFolder.path)) ?? [] where !unfinished.contains(String(name.prefix(36))) {
            let file = partsFolder.appendingPathComponent(name)
            if let damaged {
                try? files.createDirectory(at: damaged, withIntermediateDirectories: true)
                try? files.moveItem(at: file, to: damaged.appendingPathComponent(name))
            } else {
                try? files.removeItem(at: file)
            }
        }
    }

    // MARK: Space

    func missingSpace(for id: UUID) -> DownloadFailure? {
        guard let item = item(id), let total = item.totalBytes else { return nil }
        let parts = partsFolder(of: id)
        if let failure = missing(total - item.receivedBytes, at: parts) { return failure }
        // The folder itself may not exist yet.
        var folder = item.folder
        while folder.pathComponents.count > 1, FileMover.volume(of: folder) == nil { folder.deleteLastPathComponent() }
        return FileMover.volume(of: folder) == FileMover.volume(of: parts) ? nil : missing(total, at: folder)
    }

    private func missing(_ needed: Int64, at folder: URL) -> DownloadFailure? {
        guard let free = dependencies.system.freeSpace(at: folder), free < needed else { return nil }
        return .diskFull(needed: needed, available: free)
    }

    // MARK: Another disk

    /// Where the data should go when the disk it is on has no room for the rest and `folder` is on another one.
    func newPartsFolder(for item: DownloadItem, in folder: URL) -> URL? {
        guard case .failed(.diskFull(let asked, _)) = item.state else { return nil }
        // The size of a stream is only a guess, and joining needs room too.
        let needed = item.media == nil ? item.totalBytes.map { $0 - item.receivedBytes } ?? asked : asked
        let old = partsFolder(of: item.id), volume = FileMover.volume(of: folder)
        guard volume != FileMover.volume(of: old), missing(needed, at: old) != nil else { return nil }
        return volume == FileMover.volume(of: partsFolder) ? partsFolder : folder.appendingPathComponent(Self.hiddenPartsName, isDirectory: true)
    }

    /// Set when the unfinished data is on a disk that is not connected.
    func missingDisk(of item: DownloadItem) -> DownloadFailure? {
        guard let folder = item.partsFolder?.deletingLastPathComponent(), !FileManager.default.fileExists(atPath: folder.path) else { return nil }
        return .cannotWrite("the disk with its unfinished data is not connected")
    }

    /// The first step of the next try. The old data goes only when the copy is complete and `state.json` names the new place.
    func copyParts(of item: DownloadItem, to folder: URL) {
        let (id, old) = (item.id, partsFolder(of: item.id))
        let size = item.media == nil ? max(item.totalBytes ?? 0, item.receivedBytes) : item.receivedBytes
        let failure = missing(size, at: folder.deletingLastPathComponent())
        launch(id, movingTo: folder) { _ in
            if let failure { throw failure }
            do {
                let files = FileManager.default
                try files.createDirectory(at: folder, withIntermediateDirectories: true)
                Self.deleteParts(id, in: folder)
                for name in Self.names(of: id, in: old) {
                    try files.copyItem(at: old.appendingPathComponent(name), to: folder.appendingPathComponent(name))
                }
                return nil
            } catch {
                Self.deleteParts(id, in: folder)
                rmdir(folder.path)
                guard (error as? CocoaError)?.code == .fileWriteOutOfSpace else { throw DownloadFailure.cannotWrite(error.localizedDescription) }
                throw DownloadFailure.diskFull(needed: size, available: PartFile.freeSpace(at: folder.deletingLastPathComponent()) ?? 0)
            }
        }
    }

    func partsCopied(_ id: UUID, _ run: Run, to folder: URL) async {
        change(id) { $0.partsFolder = folder == partsFolder ? nil : folder }
        if newPartsFolders[id] == folder { newPartsFolders[id] = nil }
        if run.stop != .deletingData { await store.save(savedState) }
        deleteParts(id, in: run.partsFolder)
        run.partsFolder = folder
        guard run.stop == nil, let item = item(id) else { return }
        // Now the transfer itself. Its window is already open.
        continuing.insert(id)
        if item.queueID != nil { startsNow.insert(id) }
        change(id) { $0.state = .waiting }
    }
}
