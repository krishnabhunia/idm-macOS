import AppKit
import DownloadCore
import SwiftUI

/// Picks files from a list of links, copied by the user or sent by a browser.
struct LinkListView: View {
    private enum Folder: Hashable { case ofCategory, one(URL), choose }

    @Environment(AppModel.self) private var model
    @Environment(\.closePrompt) private var closePrompt
    let source: LinkListSource
    /// Nil until the links have been read.
    @State private var entries: [BatchEntry]?
    @State private var ticked: Set<UUID> = []
    /// Entries whose server has been asked for a size.
    @State private var checked: Set<UUID> = []
    @State private var highlighted: Set<UUID> = []
    @State private var type: String?
    @State private var folder = Folder.ofCategory
    @State private var start = BatchStart.queue(DownloadQueue.mainID)
    @State private var timesRead = 0

    var body: some View {
        let shown = (entries ?? []).filter { type == nil || typeName($0) == type }
        let chosen = shown.filter { ticked.contains($0.id) }
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Hint(entries.map { foundText($0.count) } ?? "")
                Spacer()
                if source == .clipboard { Button("Paste again") { timesRead += 1 } }
            }
            table(shown)
            HStack(spacing: 8) {
                Button("Select all") { ticked.formUnion(shown.map(\.id)) }.disabled(chosen.count == shown.count)
                Button("Select none") { ticked.subtract(shown.map(\.id)) }.disabled(chosen.isEmpty)
                Picker("Filter by type", selection: $type) {
                    Text("All types").tag(String?.none)
                    ForEach(typeNames, id: \.self) { Text($0).tag(String?.some($0)) }
                }
                .labelsHidden().frame(width: 150)
            }
            HStack(spacing: 10) {
                LabeledField("Save each file to") { folderPicker }
                LabeledField("Add to") { BatchStartPicker(selection: $start) }
            }
            PromptFooter {
                Hint(totalText(chosen))
            } buttons: {
                Button("Cancel") { closePrompt() }.keyboardShortcut(.cancelAction)
                Button(BatchStartPicker.addTitle(chosen.count)) { add(chosen) }.mainAction()
                    .disabled(chosen.isEmpty || folder == .choose)
            }
            if source == .clipboard {
                Hint("The browser’s “Download all links” and “Download selected links” open this same window.")
            }
        }
        .padding(16)
        .frame(width: 580)
        .task(id: timesRead) { await read() }
    }

    private func table(_ shown: [BatchEntry]) -> some View {
        Table(shown, selection: $highlighted) {
            TableColumn("File") { entry in
                Toggle(isOn: $ticked[includes: entry.id]) {
                    Text(entry.fileName).lineLimit(1).truncationMode(.middle)
                }
                .toggleStyle(.checkbox).help(entry.url.absoluteString)
            }
            TableColumn("Type") { entry in Text(typeName(entry)) }.width(min: 80, ideal: 130)
            TableColumn("Size") { entry in
                Text(entry.size == nil && !checked.contains(entry.id) ? "Checking…" : Format.size(entry.size))
                    .foregroundStyle(entry.size == nil ? Theme.secondaryText : Color.primary)
            }
            .width(min: 70, ideal: 105)
        }
        .tableStyle(.bordered)
        .frame(height: 230)
        .onKeyPress(.space) {
            guard !highlighted.isEmpty else { return .ignored }
            if highlighted.isSubset(of: ticked) { ticked.subtract(highlighted) } else { ticked.formUnion(highlighted) }
            return .handled
        }
    }

    private var folderPicker: some View {
        Picker("", selection: $folder) {
            Text("Its category folder").tag(Folder.ofCategory)
            if case .one(let url) = folder { Text(Format.path(url)).tag(folder) }
            Text("One folder…").tag(Folder.choose)
        }
        .labelsHidden()
        .onChange(of: folder) { old, new in
            guard new == .choose else { return }
            // Later, because a panel must not open while the window is being updated.
            Task { folder = FolderPanel.choose().map { .one($0) } ?? old }
        }
    }

    // MARK: Texts

    private var typeNames: [String] { Set((entries ?? []).map(typeName)).sorted() }

    private func typeName(_ entry: BatchEntry) -> String {
        if let category = model.manager.category(entry.categoryID) { return category.name }
        let fileType = (entry.fileName as NSString).pathExtension.lowercased()
        return ["", "html", "htm", "php", "asp", "aspx", "jsp"].contains(fileType) ? "Web page" : "Other"
    }

    private func foundText(_ count: Int) -> String {
        let links = count == 0 ? "No links" : count == 1 ? "1 link" : "\(count) links"
        return switch source {
        case .clipboard: "\(links) found in the text you pasted."
        case .browser(let list): "\(links) \(list.selected ? "in your selection" : "found on the page")."
        }
    }

    private func totalText(_ chosen: [BatchEntry]) -> String {
        let sizes = chosen.compactMap(\.size)
        if sizes.isEmpty { return "\(chosen.count) selected" }
        let total = Format.size(sizes.reduce(0, +))
        return "\(chosen.count) selected, \(sizes.count < chosen.count ? "at least " : "")\(total)"
    }

    // MARK: Actions

    private func read() async {
        let urls: [URL]
        var ticksEverything = false
        switch source {
        case .clipboard: urls = LinkExtractor.urls(in: NSPasteboard.general.string(forType: .string) ?? "")
        case .browser(let list):
            urls = list.links.map(\.url)
            ticksEverything = list.selected
        }
        let found = urls.map { model.manager.batchEntry(for: $0) }
        entries = found
        // Web pages and other files without a category are rarely what the user is after.
        ticked = Set(found.filter { ticksEverything || $0.categoryID != nil }.map(\.id))
        checked = []
        highlighted = []
        type = nil
        // In small groups, so the first sizes appear soon.
        for group in groups(found, limit: 20) {
            let sizes = await model.manager.sizes(for: group.entries, context: group.context)
            if Task.isCancelled { return }
            for index in entries?.indices ?? 0..<0 {
                if let id = entries?[index].id, let size = sizes[id] { entries?[index].size = size }
            }
            checked.formUnion(group.entries.map(\.id))
        }
    }

    private func add(_ chosen: [BatchEntry]) {
        var destination: URL?
        if case .one(let url) = folder { destination = url }
        for group in groups(chosen) {
            model.manager.addBatch(group.entries, folder: destination, categoryID: nil, start: start, context: group.context)
        }
        closePrompt()
    }

    /// Neighbouring entries that may be asked for in the same way, in the order of the list.
    private func groups(_ entries: [BatchEntry], limit: Int = .max) -> [(context: RequestContext, entries: [BatchEntry])] {
        var groups: [(context: RequestContext, entries: [BatchEntry])] = []
        for entry in entries {
            let context = context(for: entry.url)
            if let last = groups.last, last.context == context, last.entries.count < limit {
                groups[groups.count - 1].entries.append(entry)
            } else {
                groups.append((context, [entry]))
            }
        }
        return groups
    }

    /// The page's cookies go only to the page's own site.
    private func context(for url: URL) -> RequestContext {
        guard case .browser(let list) = source else { return RequestContext() }
        let isSameSite = url.scheme == list.page?.scheme && url.host() == list.page?.host()
        return RequestContext(referrer: list.page?.absoluteString, userAgent: list.userAgent, sourcePage: list.page,
                              cookies: isSameSite ? list.cookies : nil)
    }
}
