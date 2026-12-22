import DownloadCore
import SwiftUI

struct QueueFilesTab: View {
    @Environment(AppModel.self) private var model
    let queueID: UUID
    @State private var selection: Set<UUID> = []

    var body: some View {
        @Bindable var manager = model.manager
        let items = manager.filesLeft(inQueue: queueID)
        let order = items.map(\.id)
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 8) {
                Text("Download")
                NumberBox("Files at the same time", value: $manager[queue: queueID].simultaneous.asDouble, in: 1...50)
                Text("files at the same time")
            }
            table(items, order: order)
                .frame(minHeight: 170)
                .monospacedDigit()
                .onDeleteCommand(perform: removeSelected)
            HStack(spacing: 8) {
                moveButton("Move up", by: -1, key: .upArrow, in: order)
                moveButton("Move down", by: 1, key: .downArrow, in: order)
                Button("Remove from queue", action: removeSelected).disabled(selection.isEmpty)
            }
            Hint("Drag files to change their order, or onto another queue to move them.")
        }
    }

    private func table(_ items: [DownloadItem], order: [UUID]) -> some View {
        Table(of: DownloadItem.self, selection: $selection) {
            TableColumn("File name") { item in
                Label {
                    Text(item.fileName).lineLimit(1).truncationMode(.middle)
                } icon: {
                    Image(systemName: model.manager.category(item.categoryID)?.symbol.systemImage ?? "doc").foregroundStyle(Theme.accent)
                }
                .help(item.fileName)
            }
            TableColumn("Size") { item in Text(Format.size(item.totalBytes, isEstimate: item.sizeIsEstimate)) }
                .width(min: 60, ideal: 75)
            TableColumn("Status") { item in Text(status(item)).help(status(item)) }
                .width(min: 60, ideal: 90)
            TableColumn("Time left") { item in Text(Format.time(model.manager.secondsLeft(item.id))) }
                .width(min: 60, ideal: 85)
        } rows: {
            ForEach(items) { item in
                TableRow(item).draggable(item.id.uuidString)
            }
            .dropDestination(for: String.self) { offset, texts in drop(texts, at: offset, in: order) }
        }
        .tableStyle(.bordered)
    }

    private func moveButton(_ title: String, by step: Int, key: KeyEquivalent, in order: [UUID]) -> some View {
        let new = QueueOrder.moving(selection, by: step, in: order)
        return Button(title) { model.manager.reorder(queue: queueID, itemIDs: new) }
            .keyboardShortcut(key, modifiers: [.command, .option])
            .disabled(new == order)
    }

    private func removeSelected() {
        model.manager.move(selection, toQueue: nil)
        selection = []
    }

    private func drop(_ texts: [String], at offset: Int, in order: [UUID]) {
        let dropped = Set(texts.compactMap { UUID(uuidString: $0) }.filter { model.manager.item($0) != nil })
        let newcomers = dropped.subtracting(order)
        if !newcomers.isEmpty { model.manager.move(newcomers, toQueue: queueID) }
        model.manager.reorder(queue: queueID, itemIDs: QueueOrder.inserting(dropped, at: offset, in: order))
    }

    private func status(_ item: DownloadItem) -> String {
        let percent = item.fraction.map { "\(Int($0 * 100))%" }
        return switch item.state {
        case .notStarted: "Not started"
        case .waiting: "Waiting"
        case .connecting: "Connecting"
        case .downloading: percent ?? "Downloading"
        case .joining: "Joining"
        case .paused: percent.map { "Paused, \($0)" } ?? "Paused"
        case .retrying(let attempt, let of, _, _): "Retry \(attempt) of \(of)"
        case .urlExpired: "URL expired"
        case .failed(let failure): "Failed: \(Format.failure(failure))"
        case .finished: "Finished"
        }
    }
}

enum QueueOrder {
    /// Moves the picked files one place up (-1) or down (1). Files at the end stay there, and picked files keep their order.
    static func moving(_ picked: Set<UUID>, by step: Int, in order: [UUID]) -> [UUID] {
        var order = order
        for index in step < 0 ? Array(order.indices) : order.indices.reversed() where picked.contains(order[index]) {
            let target = index + step
            if order.indices.contains(target), !picked.contains(order[target]) { order.swapAt(index, target) }
        }
        return order
    }

    /// Puts the files at `offset`, counted before they were taken out. Files that were in another queue come last.
    static func inserting(_ ids: Set<UUID>, at offset: Int, in order: [UUID]) -> [UUID] {
        let known = order.filter(ids.contains)
        let new = ids.subtracting(known).sorted { $0.uuidString < $1.uuidString }
        return order.prefix(offset).filter { !ids.contains($0) } + known + new + order.dropFirst(offset).filter { !ids.contains($0) }
    }
}
