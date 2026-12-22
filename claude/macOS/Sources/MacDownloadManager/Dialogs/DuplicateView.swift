import DownloadCore
import SwiftUI

/// Board B4, "Already in your list".
struct DuplicateView: View {
    let pendingID: UUID
    @Environment(AppModel.self) private var model
    @Environment(\.closePrompt) private var closePrompt
    @State private var picked: DuplicateChoice?
    @State private var always = false
    /// Closing the window without an answer throws the new download away.
    @State private var isDecided = false

    private var manager: DownloadManager { model.manager }
    private var question: (pending: PendingDownload, existing: DownloadItem)? {
        guard let pending = manager.pending.first(where: { $0.id == pendingID }),
              let existing = pending.duplicateOf.flatMap({ manager.item($0) }) else { return nil }
        return (pending, existing)
    }

    var body: some View {
        WhileExists(question) { question in
            let existing = question.existing
            let choice = picked ?? suggested(existing)
            AlertLayout(title: "Already in your list", width: 404) {
                Text(DialogText.duplicate(existing), emphasising: existing.fileName)
                    .fixedSize(horizontal: false, vertical: true)
                Picker("The new download", selection: Binding(get: { choice }, set: { picked = $0 })) {
                    Text(verbatim: "Keep both, save as \(newName(for: question.pending))").tag(DuplicateChoice.keepBoth)
                    Text("Replace the existing file").tag(DuplicateChoice.replace)
                    if existing.state.isFinished { Text("Open the file I already have").tag(DuplicateChoice.openExisting) }
                }
                .pickerStyle(.radioGroup).labelsHidden()
                Toggle("Always do this", isOn: $always)
            } footer: {
                PromptFooter {
                    Button("Cancel") {
                        isDecided = true
                        manager.discard(pendingID)
                        closePrompt()
                    }
                    .keyboardShortcut(.cancelAction)
                    Button("Continue") { proceed(with: choice) }.mainAction()
                }
            }
        }
        .onDisappear { if !isDecided { manager.discard(pendingID) } }
    }

    private func suggested(_ existing: DownloadItem) -> DuplicateChoice {
        let choice = manager.settings.duplicateChoice ?? .keepBoth
        return choice == .openExisting && !existing.state.isFinished ? .keepBoth : choice
    }

    private func newName(for pending: PendingDownload) -> String {
        DialogText.freeName(pending.fileName) { name in
            let file = pending.folder.appendingPathComponent(name)
            return manager.items.contains { $0.fileURL == file } || FileManager.default.fileExists(atPath: file.path(percentEncoded: false))
        }
    }

    private func proceed(with choice: DuplicateChoice) {
        isDecided = true
        let next = manager.resolveDuplicate(pendingID, choice: choice, always: always)
        // First close: both windows belong to the same pending download, so they share one window key.
        closePrompt()
        if let next { model.open(.fileInfo(pending: next.id)) }
    }
}
