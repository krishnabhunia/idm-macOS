import DownloadCore
import SwiftUI

/// Boards B4 and B16, "Download file info".
struct FileInfoView: View {
    let pendingID: UUID
    @Environment(AppModel.self) private var model

    var body: some View {
        WhileExists(model.manager.pending.first { $0.id == pendingID }) { FileInfoForm(pending: $0) }
    }
}

/// The server's answers keep arriving while the window is open, so only what the user changed is held here.
private struct FileInfoForm: View {
    let pending: PendingDownload
    @Environment(AppModel.self) private var model
    @Environment(\.closePrompt) private var closePrompt
    @State private var editedURL: String?
    @State private var pickedCategoryID: UUID?
    @State private var isAddingCategory = false
    /// "Save as" exactly as typed. Replaces `folder` and `name` while set.
    @State private var typedPath: String?
    @State private var folder: URL?
    @State private var name: String?
    @State private var pickedRemembersFolder: Bool?
    @State private var note: String?
    /// The user pressed a button that decides about the download, so closing the window must not throw it away.
    @State private var isDecided = false

    private var manager: DownloadManager { model.manager }
    private var categoryID: UUID? { pickedCategoryID ?? pending.categoryID }
    private var category: DownloadCategory? { manager.category(categoryID) }
    private var destination: (folder: URL, name: String)? {
        let folder = folder ?? pending.folder
        if let typedPath { return DialogText.destination(typedPath, in: folder) }
        return (folder, name ?? pending.fileName)
    }
    private var remembersFolder: Bool {
        pickedRemembersFolder ?? DialogText.remembersFolder(pending, of: manager.category(pending.categoryID))
    }
    /// The user typed another address: it has to be checked before anything can start.
    private var hasNewURL: Bool { editedURL != nil && editedURL != pending.url.absoluteString }
    private var needsLogin: Bool {
        if case .loginRefused = pending.problem { !pending.isChecking } else { false }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            LabeledField("URL") {
                TextField("", text: Binding(get: { editedURL ?? pending.url.absoluteString }, set: { editedURL = $0 }))
            }
            // A stream is described by its playlist, not by one address.
            .disabled(pending.media != nil)
            HStack(alignment: .bottom, spacing: 8) {
                LabeledField("Category") { categoryPicker }
                Button("New category…") { isAddingCategory = true; model.open(.editCategory(nil)) }
            }
            HStack(alignment: .bottom, spacing: 8) {
                LabeledField("Save as") {
                    TextField("", text: Binding(get: { typedPath ?? shownPath }, set: { typedPath = $0 }))
                }
                Button("Choose…") {
                    if let chosen = DownloadFolderPanel.choose(from: destination?.folder ?? pending.folder) { use(chosen) }
                }
                .accessibilityLabel("Choose folder")
            }
            if let category {
                Toggle("Remember this folder for \(category.name)",
                       isOn: Binding(get: { remembersFolder }, set: { pickedRemembersFolder = $0 }))
            }
            LabeledField("Description") {
                TextField("", text: Binding(get: { note ?? pending.note }, set: { note = $0 }))
            }
            LabeledField("If you choose Download later, add it to") { queuePicker }
            summary
            if pending.canResume == false {
                WarningBox("This server can’t resume. If you pause, the download starts again from zero.")
            }
            PromptFooter {
                if case .browser(let browser) = pending.origin {
                    Button("Let the browser download it") {
                        model.browsers.returnToBrowser(pending.url, browser: browser)
                        throwAway()
                    }
                }
            } buttons: {
                Button("Cancel", action: throwAway).keyboardShortcut(.cancelAction)
                Button("Download later") { confirm(.later(queue: queueForLater)) }.disabled(hasNewURL || destination == nil)
                if hasNewURL {
                    Button("Check new URL", action: checkNewURL).mainAction()
                        .disabled(DialogText.webURL(editedURL ?? "") == nil)
                } else {
                    Button("Start download") { confirm(.now) }.mainAction().disabled(destination == nil)
                }
            }
        }
        .dialogBody(width: 608)
        .onChange(of: manager.categories) { old, new in
            guard isAddingCategory, let added = new.first(where: { category in !old.contains { $0.id == category.id } }) else { return }
            isAddingCategory = false
            pick(added.id)
        }
        .onChange(of: needsLogin, initial: true) { _, needsLogin in
            if needsLogin { Task { finish(); model.open(.pendingLogin(pending: pending.id)) } }
        }
        .onDisappear { if !isDecided { manager.discard(pending.id) } }
    }

    private var categoryPicker: some View {
        Picker("Category", selection: Binding(get: { categoryID }, set: { pick($0) })) {
            if categoryID == nil { Text("No category").tag(UUID?.none) }
            ForEach(manager.categories) { Text($0.name).tag(UUID?.some($0.id)) }
        }
        .wideMenu()
    }

    private var queuePicker: some View {
        Picker("If you choose Download later, add it to",
               selection: Binding(get: { queueForLater }, set: { manager.settings.queueForLater = $0 })) {
            ForEach(manager.queues) { Text(DialogText.queueChoice($0)).tag(UUID?.some($0.id)) }
            Text("No queue, I’ll start it myself").tag(UUID?.none)
        }
        .wideMenu()
    }

    private var summary: some View {
        let text = DialogText.summary(pending)
        return HStack(spacing: 11) {
            FileKindIcon(category: category)
            VStack(alignment: .leading, spacing: 1) {
                Text(text.title).font(.system(size: 15, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                if !text.detail.isEmpty { Hint(text.detail) }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if pending.isChecking {
                ProgressView().controlSize(.small).accessibilityLabel("Checking")
            } else if pending.problem != nil {
                Button("Check again") { Task { await manager.retryCheck(pending.id, login: nil, savesLogin: false) } }
            }
        }
    }

    private var shownPath: String {
        Format.path((folder ?? pending.folder).appendingPathComponent(name ?? pending.fileName))
    }

    /// The queue picked last time may have been deleted since.
    private var queueForLater: UUID? { manager.settings.queueForLater.flatMap { manager.queue($0)?.id } }

    private func pick(_ id: UUID?) {
        guard let category = manager.category(id) else { return }
        pickedCategoryID = category.id
        use(category.folder)
    }

    /// Changes the folder and keeps a file name the user typed.
    private func use(_ newFolder: URL) {
        if typedPath != nil, let typed = destination { name = typed.name }
        typedPath = nil
        folder = newFolder
    }

    private func finish() {
        isDecided = true
        closePrompt()
    }

    private func throwAway() {
        manager.discard(pending.id)
        finish()
    }

    private func confirm(_ start: StartChoice) {
        guard let destination else { return }
        var pending = pending
        pending.categoryID = categoryID
        pending.folder = destination.folder
        pending.fileName = destination.name
        pending.note = note ?? pending.note
        let remembers = remembersFolder && category != nil
        let manager = manager
        finish()
        Task { [pending] in await manager.confirm(pending, start: start, remembersFolder: remembers) }
    }

    private func checkNewURL() {
        guard let url = DialogText.webURL(editedURL ?? "") else { return }
        // Cookies belong to the site they came from.
        let context = HTTPSupport.isSameSite(url, pending.url) ? pending.context : RequestContext(userAgent: pending.context.userAgent)
        let origin = pending.origin
        let manager = manager
        throwAway()
        Task { await manager.propose(url, origin: origin, context: context) }
    }
}
