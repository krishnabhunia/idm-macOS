import AppKit
import SwiftUI
import IDMCore

struct DownloadsTable: View {
    @ObservedObject var model: Manager
    @State private var column: Int?
    @State private var ascending = true
    private let headers = ["File name", "Queue", "Size", "Status", "Time left", "Transfer rate", "Last try"]
    private let proportions: [CGFloat] = [0.302, 0.084, 0.10, 0.144, 0.11, 0.123, 0.137]

    private func rate(_ item: Download) -> Double {
        item.status == .running ? model.progress[item.id]?.bytesPerSecond ?? 0 : 0
    }

    private func timeLeft(_ item: Download) -> Double {
        if let total = item.total, rate(item) > 0 { return Double(total - item.downloaded) / rate(item) }
        return .greatestFiniteMagnitude
    }

    private func earlier(_ a: Download, _ b: Download, column: Int) -> Bool {
        switch column {
        case 0: return a.name.localizedStandardCompare(b.name) == .orderedAscending
        case 1: return (a.queue ?? "") < (b.queue ?? "")
        case 2: return (a.total ?? -1) < (b.total ?? -1)
        case 3: return (a.status.rawValue, a.fraction ?? 0) < (b.status.rawValue, b.fraction ?? 0)
        case 4: return timeLeft(a) < timeLeft(b)
        case 5: return rate(a) < rate(b)
        default: return (a.lastTry ?? .distantPast) < (b.lastTry ?? .distantPast)
        }
    }

    private var items: [Download] {
        let rows = model.library.items.filter { $0.matches(model.filter) }
        guard let column else { return rows }
        return rows.sorted { ascending ? earlier($0, $1, column: column) : earlier($1, $0, column: column) }
    }

    var body: some View {
        let rows = items
        return GeometryReader { box in
            VStack(spacing: 0) {
                header(width: box.size.width)
                Divider()
                if rows.isEmpty {
                    empty
                } else {
                    ScrollViewReader { scroll in
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(Array(rows.enumerated()), id: \.element.id) { index, item in
                                    row(item, even: index.isMultiple(of: 2), width: box.size.width).id(item.id)
                                }
                            }
                        }
                        .onChange(of: model.selection) { id in
                            if let id { scroll.scrollTo(id) }
                        }
                        .focusable()
                        .onMoveCommand { direction in
                            guard let position = rows.firstIndex(where: { $0.id == model.selection }) else { return }
                            let next = position + (direction == .down ? 1 : direction == .up ? -1 : 0)
                            if rows.indices.contains(next) { model.select(rows[next].id) }
                        }
                    }
                }
            }.background(Color(nsColor: .controlBackgroundColor))
        }
    }

    private var empty: some View {
        VStack(spacing: 12) {
            Image(systemName: "arrow.down.to.line").font(.system(size: 28)).foregroundColor(.idm)
            Text(model.library.items.isEmpty ? "No downloads yet" : "No downloads in this view").font(.headline)
            if model.library.items.isEmpty {
                Text("Add a URL or start a download in a connected browser.").foregroundColor(.secondary)
                Button("Add URL…") { model.review() }.disabled(model.prompt != nil)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func header(width: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(headers.indices, id: \.self) { i in
                Button {
                    ascending = column == i ? !ascending : true
                    column = i
                } label: {
                    HStack(spacing: 3) {
                        Text(headers[i]).lineLimit(1).minimumScaleFactor(0.8)
                        Spacer(minLength: 0)
                        if column == i { Image(systemName: ascending ? "chevron.up" : "chevron.down") }
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 8)
                    .frame(width: width * proportions[i], height: 28)
                    .contentShape(Rectangle())
                    .overlay(alignment: .trailing) { Divider() }
                }.buttonStyle(.plain)
            }
        }.background(Color.idm.opacity(0.09))
    }

    private func row(_ item: Download, even: Bool, width: CGFloat) -> some View {
        let highlight = item.id == model.selection
        let values = [item.name, item.queue ?? "", Format.size(item.total),
                      Format.status(item, library: model.library), Format.eta(item, rate(item)),
                      Format.rate(rate(item)), item.lastTry?.formatted(date: .abbreviated, time: .shortened) ?? "Not started"]
        let background = highlight ? Color.idm.opacity(0.18) : even ? Color.clear : Color.idm.opacity(0.035)
        return HStack(spacing: 0) {
            ForEach(headers.indices, id: \.self) { i in
                HStack(spacing: 7) {
                    if i == 0 { Image(systemName: item.category.symbol).foregroundColor(.idm) }
                    if i == 3 && item.status == .expired {
                        Button("Link expired") { model.select(item.id); model.repair(item) }
                            .buttonStyle(.link).foregroundColor(.red)
                    } else {
                        Text(values[i]).foregroundColor(i == 3 && item.status == .failed ? .red : .primary)
                            .lineLimit(1).truncationMode(i == 0 ? .middle : .tail)
                    }
                }
                .padding(.horizontal, 8)
                .frame(width: width * proportions[i], height: 29, alignment: .leading)
                .overlay(alignment: .trailing) { Divider().opacity(0.55) }
                .help(values[i])
            }
        }
        .font(.system(size: 12.5))
        .background(background).contentShape(Rectangle())
        .onTapGesture { model.select(item.id) }
        .contextMenu {
            Button("Details") { model.select(item.id) }
            if item.status == .running { Button("Pause") { model.pause(item.id) } }
            if item.status.canStart {
                Button("Resume") { model.start(item.id) }.disabled(model.active[item.id] != nil)
            }
            if item.status == .finished {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.destination]) }
            } else {
                Button("Cancel download…", role: .destructive) { model.remove(item, cancel: true) }
            }
        }
    }
}
