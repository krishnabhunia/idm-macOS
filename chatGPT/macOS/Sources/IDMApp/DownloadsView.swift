import AppKit
import SwiftUI
import IDMCore
import TransferKit

extension Color {
    static let idm = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.32, green: 0.78, blue: 0.69, alpha: 1)
            : NSColor(srgbRed: 0.03, green: 0.43, blue: 0.38, alpha: 1)
    })
    static let header = Color(nsColor: .controlBackgroundColor).opacity(0.72)
}

enum Format {
    static func size(_ value: Int64?) -> String {
        guard let value else { return "Unknown" }
        return ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }

    static func rate(_ value: Double) -> String {
        value > 0 ? "\(size(Int64(value)))/s" : ""
    }

    static func eta(_ item: Download, _ speed: Double) -> String {
        guard let total = item.total, speed > 0 else { return "" }
        let seconds = Int(ceil(Double(max(0, total - item.downloaded)) / speed))
        if seconds >= 3600 { return "\(seconds / 3600) h \(seconds % 3600 / 60) min" }
        return seconds >= 60 ? "\(seconds / 60) min \(seconds % 60) s" : "\(seconds) s"
    }

    static func percent(_ item: Download) -> String? {
        item.fraction.map { "\(Int(($0 * 100).rounded(.down)))%" }
    }

    static func status(_ item: Download, library: Library) -> String {
        switch item.status {
        case .running: return percent(item) ?? "Downloading"
        case .paused: return percent(item).map { "Paused, \($0)" } ?? "Paused"
        case .queued:
            guard let name = item.queue, let date = library.schedules[name] else { return "Queued" }
            return "Starts \(date.formatted(date: .omitted, time: .shortened))"
        default: return item.status.rawValue
        }
    }
}

struct DownloadsView: View {
    @ObservedObject var model: Manager

    var body: some View {
        VStack(spacing: 0) {
            ToolbarRow(model: model)
            Divider()
            HStack(alignment: .top, spacing: 0) {
                Categories(model: model).frame(width: 171)
                Divider()
                GeometryReader { box in
                    VStack(spacing: 0) {
                        DownloadsTable(model: model)
                            .frame(height: tableHeight(box.size.height))
                        Divider()
                        panels(width: box.size.width)
                    }
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .tint(.idm)
        .overlay(alignment: .bottom) {
            if let text = model.message {
                Text(text).padding(.horizontal, 18).padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule()).shadow(radius: 5)
                    .padding(.bottom, 12).allowsHitTesting(false)
            }
        }
        .sheet(item: $model.tool) { tool in sheet(tool) }
        .alert("Internet Download Manager", isPresented: Binding(
            get: { model.issue != nil }, set: { if !$0 { model.issue = nil } }
        )) { Button("OK") { model.issue = nil } } message: { Text(model.issue ?? "") }
        .onChange(of: model.filter) { name in NSApp.mainWindow?.title = name }
        .onExitCommand {
            if model.prompt != nil { model.dismissPrompt() }
            else { model.showDetails = false }
        }
    }

    private func tableHeight(_ height: CGFloat) -> CGFloat {
        let open = (model.showDetails && model.selected != nil) || model.prompt != nil
        guard open else { return max(0, height - 1) }
        let count = model.library.items.filter { $0.matches(model.filter) }.count
        return min(max(135, 29 + CGFloat(count) * 29), min(height * 0.4, 290))
    }

    private func panels(width: CGFloat) -> some View {
        ScrollView {
            HStack(alignment: .top, spacing: 16) {
                if model.showDetails, let item = model.selected {
                    TransferPanel(model: model, item: item)
                        .id(item.id)
                        .frame(width: model.prompt == nil ? min(820, width - 32) : (width - 48) * 0.56)
                }
                if let form = model.prompt {
                    FileInfo(model: model, form: form)
                        .id(form.id)
                        .frame(maxWidth: 615)
                }
                if model.prompt == nil || !model.showDetails || model.selected == nil { Spacer(minLength: 0) }
            }.padding(16)
        }
        .background(Color.idm.opacity(0.065))
    }

    @ViewBuilder private func sheet(_ tool: Tool) -> some View {
        switch tool {
        case .scheduler:
            SchedulerSheet(queue: model.queue, schedules: model.library.schedules, onSave: model.schedule)
        case .batch: BatchSheet(onAdd: model.addMany)
        case .media: MediaSheet(items: model.media, onReview: { model.review($0) }, onAdd: model.addMany)
        case .speed:
            SpeedLimitSheet(bytesPerSecond: model.library.globalLimit, shared: model.library.sharedLimit,
                            onSave: model.setGlobalLimit)
        case .logins: SiteLoginsSheet()
        case .settings:
            SettingsSheet(folder: model.library.folder, browsers: model.library.browsers, onSave: model.updateSettings)
        }
    }
}

private struct ToolbarRow: View {
    @ObservedObject var model: Manager
    private var item: Download? { model.selected }

    var body: some View {
        HStack(spacing: 0) {
            action("Add URL", "plus", disabled: model.prompt != nil) { model.review() }
            action("Resume", "play", disabled: !canResume) { if let item { model.start(item.id) } }
            action("Pause", "pause", .orange, disabled: item?.status != .running) { if let item { model.pause(item.id) } }
            action("Pause all", "pause.rectangle", .orange, disabled: !hasRunning) { model.pause(queue: nil) }
            separator
            action("Delete", "trash", .red, disabled: item == nil) {
                if let item { model.remove(item, cancel: false) }
            }
            action("Clear finished", "checkmark.circle", .red, disabled: !hasFinished) { model.clearFinished() }
            separator
            queueButtons
            separator
            utilities
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6).frame(height: 72)
        .background(Color.header)
    }

    private var separator: some View { Divider().frame(height: 46).padding(.horizontal, 4) }
    private var hasRunning: Bool { model.library.items.contains { $0.status == .running } }
    private var hasFinished: Bool { model.library.items.contains { $0.status == .finished } }
    private var canResume: Bool {
        guard let item else { return false }
        return item.status.canStart && model.active[item.id] == nil
    }

    @ViewBuilder private var queueButtons: some View {
        action("Scheduler", "clock", .blue) { model.tool = .scheduler }
        action("Start queue", "play.rectangle.on.rectangle") { model.startQueue(model.queue) }
            .help("Start \(model.queue) queue")
        action("Stop queue", "stop.rectangle", .orange) { model.pause(queue: model.queue) }
            .help("Stop \(model.queue) queue")
    }

    @ViewBuilder private var utilities: some View {
        action("Batch", "line.3.horizontal", .blue) { model.tool = .batch }
        action("Media found", "play.rectangle", .blue, disabled: model.prompt != nil) { model.tool = .media }
        action("Speed limit", "speedometer", .blue) { model.tool = .speed }
            .background(model.library.globalLimit == nil ? Color.clear : Color.idm.opacity(0.15),
                        in: RoundedRectangle(cornerRadius: 7))
        action("Site logins", "key", .blue) { model.tool = .logins }
        action("Settings", "gearshape", .secondary) { model.tool = .settings }
    }

    private func action(_ label: String, _ symbol: String, _ color: Color = .idm,
                        disabled: Bool = false, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 19)).frame(height: 22)
                    .foregroundColor(disabled ? .secondary : color)
                Text(label).font(.system(size: 12)).lineLimit(1).minimumScaleFactor(0.9)
            }
            .frame(minWidth: 72, maxWidth: 81, minHeight: 58)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(disabled).help(label)
    }
}

private struct Categories: View {
    @ObservedObject var model: Manager
    var body: some View {
        ScrollView {
            VStack(spacing: 1) {
                row("All downloads", "folder")
                ForEach(Category.allCases, id: \.self) { category in
                    row(category.rawValue, category.symbol, indent: true)
                }
                row("Unfinished", "pause").padding(.top, 12)
                row("Finished", "checkmark")
                row("Queues", "line.3.horizontal").padding(.top, 12)
                row("Main queue", "play", indent: true)
                row("Night queue", "clock", indent: true)
            }.padding(6)
        }.background(Color(nsColor: .controlBackgroundColor))
    }

    private func row(_ title: String, _ symbol: String, indent: Bool = false) -> some View {
        let chosen = model.filter == title
        let count = model.library.items.filter { $0.matches(title) }.count
        return Button { model.changeFilter(title) } label: {
            HStack(spacing: 7) {
                Image(systemName: symbol).frame(width: 14).foregroundColor(chosen ? .white : .idm)
                Text(title).fontWeight(chosen ? .semibold : .regular)
                Spacer(minLength: 0)
                Text("\(count)").monospacedDigit()
            }
            .font(.system(size: 12.5)).lineLimit(1)
            .padding(.leading, indent ? 23 : 8).padding(.trailing, 8).frame(height: 27)
            .foregroundColor(chosen ? .white : .primary)
            .background(chosen ? Color(red: 0.03, green: 0.43, blue: 0.38) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
