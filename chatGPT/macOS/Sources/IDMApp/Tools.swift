import AppKit
import IDMCore
import SwiftUI

/// A consistent compact header and button strip for the native tool sheets.
struct ToolSheet<Content: View, Actions: View>: View {
    private let title: String
    private let width: CGFloat
    private let content: Content
    private let actions: Actions

    init(_ title: String, width: CGFloat = 510, @ViewBuilder content: () -> Content,
         @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.width = width
        self.content = content()
        self.actions = actions()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                .background(Color.idm.opacity(0.08))
            Divider()
            VStack(alignment: .leading, spacing: 14) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            Divider().padding(.horizontal, 16)
            HStack(spacing: 8) { actions }.padding(16)
        }
        .frame(width: width)
        .background(Color(nsColor: .windowBackgroundColor))
        .tint(Color.idm)
        .textFieldStyle(.roundedBorder)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct ToolHint: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

private struct ToolCancel: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
    }
}

struct SchedulerSheet: View {
    @Environment(\.dismiss) private var dismiss
    private let schedules: [String: Date]
    private let onSave: (String, Date?) -> Void
    @State private var queue: String
    @State private var time: Date

    init(queue: String, schedules: [String: Date], onSave: @escaping (String, Date?) -> Void) {
        let name = queue == "Night" ? "Night" : "Main"
        self.schedules = schedules
        self.onSave = onSave
        _queue = State(initialValue: name)
        _time = State(initialValue: schedules[name] ?? Self.defaultTime(for: name))
    }

    private static func defaultTime(for name: String) -> Date {
        Calendar.current.date(bySettingHour: name == "Night" ? 1 : 9, minute: 0,
                              second: 0, of: Date()) ?? Date()
    }

    // Use the next local clock occurrence, even if the sheet was open overnight.
    private func nextStart() -> Date? {
        let calendar = Calendar.current
        var parts = calendar.dateComponents([.hour, .minute], from: time)
        parts.second = 0
        return calendar.nextDate(after: Date(), matching: parts, matchingPolicy: .strict)
    }

    var body: some View {
        ToolSheet("Scheduler") {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Queue").foregroundStyle(.secondary)
                    Picker("Queue", selection: Binding(get: { queue }, set: { name in
                        queue = name
                        time = schedules[name] ?? Self.defaultTime(for: name)
                    })) {
                        Text("Main queue").tag("Main")
                        Text("Night queue").tag("Night")
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text("Start time").foregroundStyle(.secondary)
                    DatePicker("Start time", selection: $time, displayedComponents: .hourAndMinute)
                        .labelsHidden()
                }
                .frame(width: 160, alignment: .leading)
            }
            ToolHint("Waiting downloads in this queue will start at the next occurrence of the selected time on your Mac.")
        } actions: {
            if schedules[queue] != nil {
                Button("Clear schedule") {
                    onSave(queue, nil)
                    dismiss()
                }
            }
            Spacer()
            ToolCancel()
            Button("Schedule") {
                guard let start = nextStart() else { return }
                onSave(queue, start)
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(nextStart() == nil)
        }
    }
}

struct SpeedLimitSheet: View {
    @Environment(\.dismiss) private var dismiss
    private let onSave: (Int64?, Bool) -> Void
    @State private var shared: Bool
    @State private var enabled: Bool
    @State private var amount: String

    init(bytesPerSecond: Int64?, shared: Bool, onSave: @escaping (Int64?, Bool) -> Void) {
        _shared = State(initialValue: shared)
        let current = bytesPerSecond ?? 0
        let value = current > 0 ? Double(current) / 1_000_000 : 5
        _enabled = State(initialValue: current > 0)
        _amount = State(initialValue: value.formatted(.number.grouping(.never).precision(.fractionLength(0...6))))
        self.onSave = onSave
    }

    private var limit: Int64? {
        let value = amount.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: ".")
        guard value.allSatisfy({ "0123456789.".contains($0) }), let speed = Double(value),
              let bytes = Int64(exactly: (speed * 1_000_000).rounded()), bytes > 0 else { return nil }
        return bytes
    }

    var body: some View {
        ToolSheet("Speed limit") {
            Toggle("Limit all download speeds", isOn: $enabled)
                .toggleStyle(.checkbox)
            Picker("Apply limit to", selection: $shared) {
                Text("Each transfer").tag(false)
                Text("All transfers combined").tag(true)
            }
            .pickerStyle(.segmented)
            .disabled(!enabled)
            HStack(spacing: 8) {
                Text(shared ? "Combined speed" : "Maximum speed")
                TextField("Speed in MB/s", text: $amount)
                    .frame(width: 104)
                    .disabled(!enabled)
                Text("MB/s")
            }
            if enabled && limit == nil {
                Text("Enter a positive speed in MB/s.").foregroundStyle(.red)
            }
            ToolHint(shared
                ? "Active downloads share this maximum speed. Each share adjusts as downloads start, pause, or finish. Lower file limits still apply."
                : "Each active download can use up to this speed. A lower limit on an individual file still applies.")
        } actions: {
            Spacer()
            ToolCancel()
            Button("Apply") {
                onSave(enabled ? limit : nil, shared)
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(enabled && limit == nil)
        }
    }
}

private struct BatchLinks {
    var urls: [URL] = []
    var invalid: [Int] = []

    init(_ text: String) {
        // Keep the original path and query for signed links. Only normalize
        // equivalent origins for comparison, never for the outgoing request.
        var seen = Set<String>()
        for (offset, line) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let raw = line.trimmingCharacters(in: .whitespaces)
            guard !raw.isEmpty else { continue }
            guard let url = IDMCore.Link.parse(raw),
                  var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
                invalid.append(offset + 1)
                continue
            }
            parts.scheme = parts.scheme?.lowercased()
            parts.host = parts.host?.lowercased()
            if parts.port == (parts.scheme == "https" ? 443 : 80) { parts.port = nil }
            if parts.path.isEmpty { parts.path = "/" }
            if seen.insert(parts.string ?? url.absoluteString).inserted {
                urls.append(url)
            }
        }
    }

    var summary: String {
        if invalid.isEmpty {
            return urls.count == 1 ? "1 unique URL" : "\(urls.count) unique URLs"
        }
        let examples = invalid.prefix(5).map { String($0) }.joined(separator: ", ")
        return (invalid.count == 1 ? "Check line " : "Check lines ") + examples + (invalid.count > 5 ? "…" : "")
    }
}

struct BatchSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    private let onAdd: ([URL]) -> Void

    init(onAdd: @escaping ([URL]) -> Void) {
        self.onAdd = onAdd
    }

    var body: some View {
        let links = BatchLinks(input)
        ToolSheet("Batch downloads", width: 570) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Download URLs").foregroundStyle(.secondary)
                TextEditor(text: $input)
                    .autocorrectionDisabled()
                    .accessibilityLabel("Download URLs")
                    .padding(5)
                    .frame(height: 137)
                    .background(Color(nsColor: .textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor)))
            }
            ToolHint("Enter one HTTP or HTTPS URL per line. Duplicate links are skipped.")
        } actions: {
            Text(links.summary)
                .foregroundColor(links.invalid.isEmpty ? .secondary : .red)
                .font(.callout)
            Spacer()
            ToolCancel()
            Button("Add downloads") {
                onAdd(links.urls)
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(links.urls.isEmpty || !links.invalid.isEmpty)
        }
    }
}

struct MediaChoice: Identifiable {
    let url: URL
    let name: String
    let format: String
    let quality: String?
    let size: Int64?

    init(url: URL, name: String, format: String = "", quality: String? = nil, size: Int64? = nil) {
        self.url = url
        self.name = name
        self.format = format
        self.quality = quality
        self.size = size
    }

    var id: URL { url }

    var details: String {
        var parts = [url.host ?? "", format, quality ?? ""].filter { !$0.isEmpty }
        if let size, size >= 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
        }
        return parts.joined(separator: " · ")
    }
}

struct MediaSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Set<URL>
    private let items: [MediaChoice]
    private let onReview: (URL) -> Void
    private let onAdd: ([URL]) -> Void

    init(items: [MediaChoice], onReview: @escaping (URL) -> Void,
         onAdd: @escaping ([URL]) -> Void) {
        var seen = Set<URL>()
        let unique = items.filter {
            IDMCore.Link.parse($0.url.absoluteString) != nil && seen.insert($0.id).inserted
        }
        self.items = unique
        self.onReview = onReview
        self.onAdd = onAdd
        _selection = State(initialValue: Set(unique.prefix(1).map(\.id)))
    }

    private func row(_ item: MediaChoice) -> some View {
        let audio = Category.detect(item.name) == .music || item.format.lowercased().hasPrefix("audio")
        return Toggle(isOn: Binding(get: { selection.contains(item.id) }, set: { isSelected in
            if isSelected { selection.insert(item.id) } else { selection.remove(item.id) }
        })) {
            HStack(spacing: 10) {
                Image(systemName: audio ? "music.note" : "play.rectangle")
                    .foregroundStyle(Color.idm)
                    .frame(width: 19)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name.isEmpty ? IDMCore.Link.fileName(nil, url: item.url) : item.name)
                        .lineLimit(1).truncationMode(.middle)
                    Text(item.details)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .toggleStyle(.checkbox)
        .padding(.horizontal, 10)
        .frame(height: 55)
        .background(selection.contains(item.id) ? Color.idm.opacity(0.13) : .clear)
    }

    var body: some View {
        ToolSheet("Media found", width: 558) {
            if items.isEmpty {
                ToolHint("On a page with downloadable media, click the IDM extension in your browser. In Safari, choose Media found from the extension menu.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(items) { item in
                            row(item)
                            if item.id != items.last?.id { Divider() }
                        }
                    }
                }
                .frame(height: CGFloat(min(items.count, 5)) * 56)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor)))
                ToolHint("Select one file to review its details or several to add together.")
            }
        } actions: {
            Text("\(selection.count) selected").foregroundStyle(.secondary).font(.callout)
            Spacer()
            ToolCancel()
            Button(selection.count == 1 ? "Review file" : "Add selected") {
                let urls = items.filter { selection.contains($0.id) }.map(\.url)
                guard let first = urls.first else { return }
                dismiss()
                if urls.count == 1 { onReview(first) } else { onAdd(urls) }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(selection.isEmpty)
        }
    }
}

struct SettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var folder: URL
    @State private var browsers: Set<String>
    private let onSave: (URL, Set<String>) -> Void

    init(folder: URL, browsers: Set<String>, onSave: @escaping (URL, Set<String>) -> Void) {
        _folder = State(initialValue: folder)
        _browsers = State(initialValue: browsers)
        self.onSave = onSave
    }

    private var folderLabel: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = folder.path
        return path.hasPrefix(home + "/") ? "~" + String(path.dropFirst(home.count)) : path
    }

    @MainActor
    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.title = "Default download folder"
        panel.prompt = "Choose"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = folder
        if panel.runModal() == .OK, let selected = panel.url { folder = selected }
    }

    var body: some View {
        ToolSheet("Settings") {
            VStack(alignment: .leading, spacing: 6) {
                Text("Default download folder").foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    Image(systemName: "folder").foregroundStyle(Color.idm)
                    Text(folderLabel)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(folder.path)
                    Spacer()
                    Button("Choose…") { chooseDirectory() }
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("Show the IDM download prompt in").foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading),
                                    GridItem(.flexible(), alignment: .leading)], spacing: 10) {
                    ForEach(["Safari", "Chrome", "Edge", "Firefox"], id: \.self) { browser in
                        Toggle(browser, isOn: Binding(get: { browsers.contains(browser) }, set: { enabled in
                            if enabled { browsers.insert(browser) } else { browsers.remove(browser) }
                        }))
                        .toggleStyle(.checkbox)
                    }
                }
            }
            ToolHint("Each browser needs its IDM extension. Cancelling the initial prompt lets the browser handle that file. Once IDM starts a transfer, cancelling stops it in IDM.")
        } actions: {
            Spacer()
            ToolCancel()
            Button("Save") {
                onSave(folder, browsers)
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
        }
    }
}
