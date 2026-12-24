import DownloadCore
import SwiftUI

struct SchedulerView: View {
    @Environment(AppModel.self) private var model
    @State private var picked: UUID?
    @State private var tab: QueueTab
    @State private var toDelete: QueueToDelete?

    init(tab: QueueTab = .schedule) { self.tab = tab }

    /// Starts with the queue that is selected in the main window.
    private var queueID: UUID {
        if let picked, model.manager.queue(picked) != nil { return picked }
        if case .queue(let id) = model.sidebar, model.manager.queue(id) != nil { return id }
        return DownloadQueue.mainID
    }

    var body: some View {
        let queue = model.manager[queue: queueID]
        HStack(spacing: 0) {
            queueList.frame(width: 200).background(Color.primary.opacity(0.03))
            Divider()
            VStack(spacing: 0) {
                header(queue)
                Group {
                    switch tab {
                    case .schedule: QueueScheduleTab(queueID: queue.id)
                    case .files: QueueFilesTab(queueID: queue.id)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .id(queue.id)
            }
        }
        .frame(minWidth: 700, idealWidth: 700, minHeight: 510, idealHeight: 510)
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: model.manager.queues.map(\.id)) { old, new in
            if let added = new.first(where: { !old.contains($0) }) { picked = added }
        }
        .onChange(of: model.schedulerRequest, initial: true) {
            // "Edit schedule…" in the main window asks for this queue.
            guard let id = model.schedulerRequest else { return }
            picked = id
            tab = .schedule
            model.schedulerRequest = nil
        }
        .sheet(item: $toDelete) { question in
            ConfirmSheet(title: "Delete \(question.queue.name)?", message: question.message, deleteTitle: "Delete queue") {
                model.manager.deleteQueue(question.id)
            }
        }
    }

    // MARK: Left

    private var queueList: some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(model.manager.queues) { queue in
                        QueueRow(queue: queue, isSelected: queue.id == queueID) { picked = queue.id }
                    }
                }
                .focusable()
                .onMoveCommand(perform: selectNext)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Queues")
            sideButton("New queue…", symbol: "plus") { model.open(.editQueue(nil)) }
            sideButton("Rename…") { model.open(.editQueue(queueID)) }
            sideButton("Delete queue…", symbol: "trash") {
                let queue = model.manager[queue: queueID]
                toDelete = QueueToDelete(queue: queue, fileCount: model.manager.filesLeft(inQueue: queue.id).count)
            }
            .disabled(queueID == DownloadQueue.mainID)
        }
        .padding(.vertical, 10).padding(.horizontal, 8)
    }

    private func sideButton(_ title: String, symbol: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol) }
                Text(title)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func selectNext(_ direction: MoveCommandDirection) {
        let ids = model.manager.queues.map(\.id)
        guard let index = ids.firstIndex(of: queueID) else { return }
        switch direction {
        case .up: picked = ids[max(0, index - 1)]
        case .down: picked = ids[min(ids.count - 1, index + 1)]
        default: break
        }
    }

    // MARK: Right

    private func header(_ queue: DownloadQueue) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(queue.name).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
                    Text(headline(queue)).foregroundStyle(Theme.secondaryText)
                }
                Spacer()
                // No keyboard shortcut: Return in one of the fields below must not start the queue.
                if queue.isRunning {
                    Button("Stop") { model.manager.stopQueue(queue.id) }
                } else {
                    Button("Start now") { model.manager.startQueue(queue.id) }
                        .buttonStyle(.borderedProminent).tint(Theme.accentFill)
                }
            }
            .padding(.horizontal, 16)
            PaneTabs(items: [.init(tab: .schedule, title: "Schedule"), .init(tab: .files, title: "Files in the queue")],
                     selection: $tab)
        }
        .padding(.top, 12)
        .background(Theme.titleBar)
    }

    private func headline(_ queue: DownloadQueue) -> String {
        if !queue.isRunning, let start = queue.schedule.startsAt, !queue.schedule.days.isEmpty { return "Starts at \(start.text)" }
        return queue.summary(fileCount: model.manager.filesLeft(inQueue: queue.id).count)
    }
}

enum QueueTab: Hashable { case schedule, files }

/// What was asked, so the question does not change while its window closes.
private struct QueueToDelete: Identifiable {
    let queue: DownloadQueue
    let fileCount: Int
    var id: UUID { queue.id }

    var message: String {
        switch fileCount {
        case 0: "It has no files."
        case 1: "Its file stays in the list, without a queue."
        default: "Its \(fileCount) files stay in the list, without a queue."
        }
    }
}

private struct QueueRow: View {
    @Environment(AppModel.self) private var model
    let queue: DownloadQueue
    let isSelected: Bool
    let select: () -> Void
    @State private var isDropTarget = false

    var body: some View {
        Button(action: select) {
            HStack(spacing: 9) {
                Image(systemName: queue.schedule.startsAt == nil ? "text.line.first.and.arrowtriangle.forward" : "clock")
                    .foregroundStyle(isSelected ? Color.white : Theme.accent)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(queue.name).fontWeight(.semibold).lineLimit(1)
                    Text(queue.summary(fileCount: model.manager.filesLeft(inQueue: queue.id).count))
                        .font(.system(size: 12))
                        .foregroundStyle(isSelected ? Color.white : Theme.secondaryText)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .padding(.vertical, 7).padding(.horizontal, 9)
            .background(background, in: .rect(cornerRadius: 7))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .dropDestination(for: String.self) { texts, _ in
            let ids = Set(texts.compactMap { UUID(uuidString: $0) })
            guard !ids.isEmpty else { return false }
            model.manager.move(ids, toQueue: queue.id)
            return true
        } isTargeted: { isDropTarget = $0 }
    }

    private var background: Color {
        if isSelected { return Theme.accentFill }
        return isDropTarget ? Theme.selection : .clear
    }
}

extension DownloadManager {
    /// Lets a control be bound to one part of a queue: `$manager[queue: id].retries`.
    subscript(queue id: UUID) -> DownloadQueue {
        get { queue(id) ?? DownloadQueue(id: id, name: "") }
        set { if queue(id) != nil { update(newValue) } }
    }

    /// Finished files have left the queue, also when they still remember which one it was.
    func filesLeft(inQueue id: UUID) -> [DownloadItem] { items(inQueue: id).filter { !$0.state.isFinished } }
}

extension DownloadQueue {
    /// Monday first, as on the boards.
    static let weekdays: [(day: Weekday, name: String)] =
        [(2, "Mon"), (3, "Tue"), (4, "Wed"), (5, "Thu"), (6, "Fri"), (7, "Sat"), (1, "Sun")]

    /// "3 files, running", "1 file, 01:00 daily", "2 files, 01:00 Mon Thu", "1 file, not running"
    func summary(fileCount: Int) -> String {
        let files = fileCount == 1 ? "1 file" : "\(fileCount) files"
        if isRunning { return "\(files), running" }
        guard let start = schedule.startsAt, !schedule.days.isEmpty else { return "\(files), not running" }
        let days = schedule.days.count == 7
            ? "daily" : Self.weekdays.filter { schedule.days.contains($0.day) }.map(\.name).joined(separator: " ")
        return "\(files), \(start.text) \(days)"
    }
}
