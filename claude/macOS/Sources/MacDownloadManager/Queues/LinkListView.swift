import AppKit
import DownloadCore
import SwiftUI

/// Picks files from a list of links, copied by the user or sent by a browser.
struct LinkListView: View {
    private enum Folder: Hashable { case ofCategory, one(URL), choose }
    /// What the table shows is part of its rows, so that a row is drawn again when it changes.
    private struct Row: Identifiable {
        let entry: BatchEntry
        let isTicked: Bool, isChecking: Bool, isHighlighted: Bool
        var id: UUID { entry.id }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.closePrompt) private var closePrompt
    let source: LinkListSource
    /// Nil until the links have been read.
    @State private var entries: [BatchEntry]?
    @State private var ticked: Set<UUID> = []
    /// Entries whose server has been asked for a size, and those whose server has answered.
    @State private var asked: Set<UUID> = []
    @State private var checked: Set<UUID> = []
    @State private var laterChecks: [Task<Void, Never>] = []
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
                Hint(entries.map { source.foundText($0.count) } ?? "")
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
                .wideMenu().frame(width: 150)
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
        .onChange(of: ticked) { laterChecks.append(Task { await checkSizes() }) }
        .onDisappear { laterChecks.forEach { $0.cancel() } }
    }

    private func table(_ shown: [BatchEntry]) -> some View {
        let rows = shown.map {
            Row(entry: $0, isTicked: ticked.contains($0.id), isChecking: asked.contains($0.id) && !checked.contains($0.id),
                isHighlighted: highlighted.contains($0.id))
        }
        return Table(rows, selection: $highlighted) {
            TableColumn("File") { row in
                Toggle(isOn: Binding { row.isTicked } set: { ticked[includes: row.id] = $0 }) {
                    Text(row.entry.fileName).lineLimit(1).truncationMode(.middle)
                }
                .toggleStyle(.checkbox).help(row.entry.url.absoluteString)
            }
            .width(min: 180, ideal: 271)
            TableColumn("Type") { row in Text(typeName(row.entry)) }.width(min: 80, ideal: 125, max: 140)
            TableColumn("Size") { row in
                Text(row.isChecking ? "Checking…" : Format.size(row.entry.size))
                    .coloured(row.entry.size == nil ? Theme.secondaryText : .primary, unless: row.isHighlighted)
            }
            .width(min: 70, ideal: 100, max: 115)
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
        .wideMenu()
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
        asked = []
        checked = []
        highlighted = []
        type = nil
        await checkSizes()
    }

    private func checkSizes() async {
        let new = source.entriesToCheck(entries ?? [], ticked: ticked).filter { !asked.contains($0.id) }
        asked.formUnion(new.map(\.id))
        // In small groups, so the first sizes appear soon.
        for group in groups(new, limit: 20) {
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
            let context = source.context(for: entry.url)
            if let last = groups.last, last.context == context, last.entries.count < limit {
                groups[groups.count - 1].entries.append(entry)
            } else {
                groups.append((context, [entry]))
            }
        }
        return groups
    }
}

extension LinkListSource {
    /// "5 links found on the page."
    func foundText(_ count: Int) -> String {
        let links = count == 0 ? "No links" : count == 1 ? "1 link" : "\(count) links"
        return switch self {
        case .clipboard: "\(links) found in the text you pasted."
        // Pasted into the list, or dropped on it.
        case .browser(let list) where list.page == nil: "\(links) found."
        case .browser(let list): "\(links) \(list.selected ? "in your selection" : "found on the page")."
        }
    }

    /// Asking for a size is a real request with the user's cookies. A web page may also link to "log out" or "delete",
    /// so its links are left alone until they are ticked.
    func entriesToCheck(_ entries: [BatchEntry], ticked: Set<UUID>) -> [BatchEntry] {
        self == .clipboard ? entries : entries.filter { ticked.contains($0.id) }
    }

    /// The browser read the cookies for the first link. They go along only when that link, this one and the page are on one site.
    func context(for url: URL) -> RequestContext {
        guard case .browser(let list) = self else { return RequestContext() }
        let isSameSite = [list.page, list.links.first?.url].allSatisfy { $0.map { HTTPSupport.isSameSite(url, $0) } ?? false }
        return RequestContext(referrer: list.page?.absoluteString, userAgent: list.userAgent, sourcePage: list.page,
                              cookies: isSameSite ? list.cookies : nil)
    }
}
