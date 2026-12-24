import DownloadCore
import SwiftUI

/// Categories, states and queues, each with the number of files in it.
struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("showsQueuesInSidebar") private var showsQueues = true
    @State private var queueToDelete: DownloadQueue?

    var body: some View {
        List(selection: selection) {
            Section {
                row("All downloads", MainSymbol.allDownloads, .all)
                ForEach(model.manager.categories) { category in
                    row(category.name, category.symbol.systemImage, .category(category.id), isChild: true)
                }
            }
            Section {
                row("Unfinished", MainSymbol.unfinished, .unfinished)
                row("Finished", MainSymbol.finished, .finished)
            }
            Section {
                queuesRow
                if showsQueues {
                    ForEach(model.manager.queues) { queue in
                        row(queue.name, queue.schedule.startsAt == nil ? MainSymbol.queue : MainSymbol.scheduledQueue,
                            .queue(queue.id), isChild: true)
                            .contextMenu { queueMenu(queue) }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .alert("Delete \(queueToDelete?.name ?? "queue")?", isPresented: isAskingToDelete, presenting: queueToDelete) { queue in
            Button("Delete queue", role: .destructive) { model.manager.deleteQueue(queue.id) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its files stay in the list, without a queue.")
        }
        .onChange(of: model.manager.queues.map(\.id)) { _, ids in
            if case .queue(let id) = model.sidebar, !ids.contains(id) { model.sidebar = .queues }
        }
        .onChange(of: model.manager.categories.map(\.id)) { _, ids in
            if case .category(let id) = model.sidebar, !ids.contains(id) { model.sidebar = .all }
        }
    }

    private var selection: Binding<SidebarItem?> {
        // Clicking the empty part of the list clears its selection. Something must stay chosen.
        Binding { model.sidebar } set: { if let item = $0 { model.sidebar = item } }
    }

    private var isAskingToDelete: Binding<Bool> {
        Binding { queueToDelete != nil } set: { if !$0 { queueToDelete = nil } }
    }

    private func row(_ name: String, _ symbol: String, _ item: SidebarItem, isChild: Bool = false) -> some View {
        SidebarRow(name: name, symbol: symbol, count: model.manager.items.count(where: item.contains), isSelected: model.sidebar == item)
            .padding(.leading, isChild ? 18 : 0)
            .tag(item)
    }

    private var queuesRow: some View {
        SidebarRow(name: "Queues", symbol: MainSymbol.queues,
                   count: model.manager.items.count(where: SidebarItem.queues.contains), isSelected: model.sidebar == .queues)
            // The arrow stands after the name, so that the count stays in line with the others.
            .overlay(alignment: .leading) {
                HStack(spacing: 6) {
                    Text("Queues").hidden()
                    Button { showsQueues.toggle() } label: {
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                            .rotationEffect(.degrees(showsQueues ? 90 : 0))
                            .frame(width: 12, height: 16).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(showsQueues ? "Hide queues" : "Show queues")
                }
                .padding(.leading, SidebarRow.nameStart)
            }
            .tag(SidebarItem.queues)
    }

    /// Board B12, "Right-click a queue".
    @ViewBuilder private func queueMenu(_ queue: DownloadQueue) -> some View {
        Button("Start now") { model.manager.startQueue(queue.id) }.disabled(queue.isRunning)
        Button("Stop") { model.manager.stopQueue(queue.id) }.disabled(!queue.isRunning)
        Button("Edit schedule…") {
            model.schedulerRequest = queue.id
            model.open(.scheduler)
        }
        Divider()
        Button("Rename…") { model.open(.editQueue(queue.id)) }
        Button("Delete queue…") { queueToDelete = queue }.disabled(queue.isMain)
    }
}

private struct SidebarRow: View {
    private static let iconWidth: CGFloat = 18, spacing: CGFloat = 7
    static let nameStart = iconWidth + spacing

    let name: String
    let symbol: String
    let count: Int
    let isSelected: Bool

    var body: some View {
        HStack(spacing: Self.spacing) {
            Image(systemName: symbol).frame(width: Self.iconWidth)
                .coloured(Theme.accent, unless: isSelected)
                .accessibilityHidden(true)
            Text(name).lineLimit(1)
            Spacer(minLength: 4)
            Text("\(count)").monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}

/// SF Symbols of the sidebar, apart from those of the categories.
enum MainSymbol {
    static let allDownloads = "folder", unfinished = "pause", finished = "checkmark", queues = "line.3.horizontal"
    static let queue = "text.line.first.and.arrowtriangle.forward", scheduledQueue = "clock"
    static let all = [allDownloads, unfinished, finished, queues, queue, scheduledQueue]
}
