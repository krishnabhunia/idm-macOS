import DownloadCore
import SwiftUI
import UniformTypeIdentifiers

/// The list of downloads (boards B1 and B2).
struct DownloadTable: View {
    @Environment(AppModel.self) private var model
    @State private var sortOrder: [KeyPathComparator<DownloadRow>] = []
    @State private var columns = SavedColumns.load()
    /// The file under the pointer when a drag began.
    @State private var draggedID: UUID?

    var body: some View {
        @Bindable var model = model
        let rows = sortedRows()
        Table(of: DownloadRow.self, selection: $model.selection, sortOrder: $sortOrder, columnCustomization: $columns) {
            tableColumns
        } rows: {
            ForEach(rows) { row in
                TableRow(row).itemProvider { dragItem(for: row) }
            }
            .onInsert(of: canReorder ? [.downloadInList] : []) { index, _ in move(to: index, in: rows) }
        }
        .alternatingRowBackgrounds(rows.isEmpty ? .disabled : .enabled)
        .contextMenu(forSelectionType: UUID.self) { ids in
            DownloadMenu(ids: ids, model: model)
        } primaryAction: { ids in
            model.openDownloads(ids)
        }
        .overlay { if rows.isEmpty { NothingHereView() } }
        .onChange(of: columns) { SavedColumns.save(columns) }
        // A queue is shown in its own order, so that files can be dragged to another place in it.
        .onChange(of: model.sidebar) { if case .queue = model.sidebar { sortOrder = [] } }
    }

    /// The smallest widths leave room for the longest usual text. The file name gives way first.
    @TableColumnBuilder<DownloadRow, KeyPathComparator<DownloadRow>>
    private var tableColumns: some TableColumnContent<DownloadRow, KeyPathComparator<DownloadRow>> {
        TableColumn("File name", value: \.fileName) { FileNameCell(row: $0) }
            .width(min: 140, ideal: 330)
            .customizationID("name")
            .disabledCustomizationBehavior(.visibility)
        TableColumn("Queue", value: \.queueName) { Text($0.queueName) }
            .width(min: 50, ideal: 84)
            .customizationID("queue")
        TableColumn("Size", value: \.size) { Text($0.sizeText).monospacedDigit() }
            .width(min: 84, ideal: 100)
            .customizationID("size")
        TableColumn("Status", value: \.statusOrder) { StatusCell(row: $0, model: model) }
            .width(min: 132, ideal: 156)
            .customizationID("status")
        TableColumn("Time left", value: \.secondsLeft) { TimeLeftCell(id: $0.id, model: model) }
            .width(min: 76, ideal: 104)
            .customizationID("timeLeft")
        TableColumn("Transfer rate", value: \.bytesPerSecond) { RateCell(id: $0.id, model: model) }
            .width(min: 80, ideal: 104)
            .customizationID("rate")
        TableColumn("Last try", value: \.lastTry) { Text($0.lastTryText).monospacedDigit().help($0.lastTryText) }
            .width(min: 100, ideal: 130)
            .customizationID("lastTry")
    }

    private func sortedRows() -> [DownloadRow] {
        let manager = model.manager
        let files = model.sidebar.files(in: manager.items, matching: model.searchText)
        // Live numbers change four times a second. They are read here only when the order depends on them.
        let live: [PartialKeyPath<DownloadRow>] = [\.secondsLeft, \.bytesPerSecond]
        let isSortedByLiveNumbers = sortOrder.contains { live.contains($0.keyPath) }
        let rows = files.map { item in
            var row = DownloadRow(item, queue: item.queueID.flatMap { manager.queue($0) }, category: manager.category(item.categoryID))
            row.isSelected = model.selection.contains(item.id)
            if isSortedByLiveNumbers {
                row.secondsLeft = manager.secondsLeft(item.id) ?? .infinity
                row.bytesPerSecond = manager.progress[item.id]?.bytesPerSecond ?? 0
            }
            return row
        }
        return sortOrder.isEmpty ? rows : rows.sorted(using: sortOrder)
    }

    // MARK: Dragging

    private var canReorder: Bool {
        guard case .queue = model.sidebar else { return false }
        return sortOrder.isEmpty && model.searchText.isEmpty
    }

    /// Finished files can be dropped in Finder or another app. Others can only be moved inside their queue.
    private func dragItem(for row: DownloadRow) -> NSItemProvider? {
        guard let item = model.manager.item(row.id) else { return nil }
        draggedID = item.id
        if item.state.isFinished { return NSItemProvider(object: item.fileURL as NSURL) }
        guard canReorder else { return nil }
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: UTType.downloadInList.identifier, visibility: .ownProcess) { done in
            done(Data(), nil)
            return nil
        }
        return provider
    }

    private func move(to index: Int, in rows: [DownloadRow]) {
        guard case .queue(let queue) = model.sidebar, let draggedID else { return }
        let moving = model.selection.contains(draggedID) ? model.selection : [draggedID]
        model.manager.reorder(queue: queue, itemIDs: DownloadRow.reordered(rows.map(\.id), moving: moving, to: index))
    }
}

extension UTType {
    /// A row dragged inside the list. Declared in Info.plist.
    static let downloadInList = UTType(exportedAs: "io.github.krishnabhunia.mac-internet-files-download-manager.row")
}

/// Which columns are shown and in what order, kept between launches.
private enum SavedColumns {
    private static let key = "DownloadColumns"

    static func load() -> TableColumnCustomization<DownloadRow> {
        guard let data = UserDefaults.standard.data(forKey: key),
              let saved = try? JSONDecoder().decode(TableColumnCustomization<DownloadRow>.self, from: data) else { return .init() }
        return saved
    }

    static func save(_ columns: TableColumnCustomization<DownloadRow>) {
        if let data = try? JSONEncoder().encode(columns) { UserDefaults.standard.set(data, forKey: key) }
    }
}

// MARK: Cells
// They get what they need as values. macOS can update the cell of a table without the environment of its window, and
// reading `AppModel` from there would then end the app. The same goes for the right-click menu.

private struct FileNameCell: View {
    let row: DownloadRow

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: row.symbol).frame(width: 18)
                .coloured(Theme.accent, unless: row.isSelected)
                .accessibilityHidden(true)
            Text(row.fileName).truncationMode(.middle)
        }
        .help(row.fileName)
    }
}

private struct StatusCell: View {
    let row: DownloadRow
    let model: AppModel

    var body: some View {
        switch row.status {
        case .plain(let text): Text(text).help(text)
        case .problem(let text):
            Text(text).fontWeight(.semibold).help(text)
                .coloured(Theme.error, unless: row.isSelected)
        case .downloading: progress
        }
    }

    @ViewBuilder private var progress: some View {
        let live = model.manager.progress[row.id], item = model.manager.item(row.id)
        if let fraction = item?.fraction(live: live) {
            HStack(spacing: 8) {
                Text("\(Int(fraction * 100))%").monospacedDigit().frame(width: 34, alignment: .leading)
                FlatProgressBar(fraction: fraction, height: 7, fill: Theme.accent, isSelected: row.isSelected)
            }
        } else {
            Text("Downloading, \(Format.size(live?.received ?? item?.receivedBytes))").monospacedDigit()
        }
    }
}

private struct TimeLeftCell: View {
    let id: UUID
    let model: AppModel
    var body: some View { Text(Format.time(model.manager.secondsLeft(id))).monospacedDigit() }
}

private struct RateCell: View {
    let id: UUID
    let model: AppModel

    var body: some View {
        if let progress = model.manager.progress[id] { Text(Format.speed(progress.bytesPerSecond)).monospacedDigit() }
    }
}

/// For an empty category, queue or search.
private struct NothingHereView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 8) {
            if model.searchText.isEmpty {
                Text("No downloads here").font(.system(size: 15, weight: .semibold))
                Hint(hint)
            } else {
                Text("No downloads match “\(model.searchText)”").font(.system(size: 15, weight: .semibold))
                Button("Clear search") { model.searchText = "" }.buttonStyle(.bordered)
            }
        }
        .multilineTextAlignment(.center)
        .padding(24)
    }

    private var hint: String {
        switch model.sidebar {
        case .category(let id): "Files of the category \(model.manager.category(id)?.name ?? "") appear here."
        case .queue, .queues: "To add a file, right-click it and choose Move to queue."
        case .unfinished: "Everything has been downloaded."
        case .finished, .all: "Files appear here when they have been downloaded."
        }
    }
}

// MARK: Right-click menu

/// Board B1 for one file. For several files, only what makes sense for all of them.
private struct DownloadMenu: View {
    let ids: Set<UUID>
    let model: AppModel

    var body: some View {
        let items = model.items(ids)
        if items.isEmpty {
            Button("Add URL…") { model.open(.addURL) }
        } else {
            Button("Open") { model.openDownloads(ids) }
                .keyboardShortcut(.return, modifiers: [])
                .disabled(!items.allSatisfy(\.state.isFinished))
            Button("Show in Finder") { model.showInFinder(items) }.keyboardShortcut("r")
            Divider()
            transferItems(items)
            Divider()
            queueMenu(items)
            if items.count == 1 {
                Button("Limit speed…") { model.limitSpeed(items[0].id) }.disabled(items[0].state.isFinished)
            }
            Button(items.count == 1 ? "Copy URL" : "Copy URLs") { model.copyURLs(ids) }.keyboardShortcut("c")
            if items.count == 1 {
                Button("Get Info") { model.open(.getInfo(items[0].id)) }.keyboardShortcut("i")
            }
            Divider()
            Button("Remove…") { model.askToRemove(ids) }.keyboardShortcut(.delete)
        }
    }

    @ViewBuilder private func transferItems(_ items: [DownloadItem]) -> some View {
        let canPause = items.contains(where: \.state.canBePaused), canResume = items.contains(where: \.state.canBeResumed)
        if canPause { Button("Pause") { model.pauseFiles(ids) }.keyboardShortcut(.space, modifiers: []) }
        if canPause && canResume {
            Button("Resume") { model.resumeFiles(ids) }
        } else if !canPause {
            Button("Resume") { model.resumeFiles(ids) }.keyboardShortcut(.space, modifiers: []).disabled(!canResume)
        }
        if items.count == 1 {
            Button("Refresh URL…") { model.open(.urlExpired(items[0].id)) }.disabled(!items[0].canRefreshURL)
            Button("Restart from the beginning…") { model.open(.confirmRestart(items[0].id)) }.disabled(items[0].state.isFinished)
        }
    }

    private func queueMenu(_ items: [DownloadItem]) -> some View {
        Menu("Move to queue") {
            ForEach(model.manager.queues) { queue in
                Button(queue.name) { model.manager.move(ids, toQueue: queue.id) }
                    .disabled(items.allSatisfy { $0.queueID == queue.id })
            }
            Divider()
            Button("No queue") { model.manager.move(ids, toQueue: nil) }
                .disabled(items.allSatisfy { $0.queueID == nil })
        }
        .disabled(items.allSatisfy(\.state.isFinished))
    }
}
