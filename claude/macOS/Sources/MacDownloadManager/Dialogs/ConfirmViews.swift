import AppKit
import DownloadCore
import SwiftUI

/// Board B13, "Pausing loses 1.2 GB". Quitting asks the same question about every running download.
struct ConfirmPauseView: View {
    let ids: Set<UUID>
    let quits: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.closePrompt) private var closePrompt

    private var manager: DownloadManager { model.manager }
    /// Nil when everything that would be lost has finished in the meantime.
    private var loss: (bytes: Int64, files: [DownloadItem])? {
        let files = manager.items.filter { (quits || ids.contains($0.id)) && manager.bytesLostByPausing([$0.id]) > 0 }
        return files.isEmpty ? nil : (manager.bytesLostByPausing(Set(files.map(\.id))), files)
    }

    var body: some View {
        WhileExists(loss) { loss in
            AlertLayout(title: "\(quits ? "Quitting" : "Pausing") loses \(Format.size(loss.bytes))", width: 460) {
                Text(DialogText.losing(loss.files, quits: quits), emphasising: loss.files[0].fileName)
                    .fixedSize(horizontal: false, vertical: true)
            } footer: {
                PromptFooter {
                    Button(quits ? "Quit anyway" : "Pause anyway", action: proceed).destructiveAction()
                    Button("Keep downloading", action: closePrompt).mainAction()
                }
            }
            .escapeCloses(closePrompt)
        }
    }

    private func proceed() {
        closePrompt()
        guard quits else { return manager.pause(ids) }
        // The app delegate stops the downloads and saves before the app quits.
        model.isQuitConfirmed = true
        NSApp.terminate(nil)
    }
}

/// Board B13, both "Remove" questions.
struct ConfirmRemoveView: View {
    let ids: Set<UUID>
    @Environment(AppModel.self) private var model
    @Environment(\.closePrompt) private var closePrompt

    private var items: [DownloadItem]? {
        let items = model.manager.items.filter { ids.contains($0.id) }
        return items.isEmpty ? nil : items
    }

    var body: some View {
        WhileExists(items) { items in
            let text = DialogText.remove(items)
            let areFinished = items.allSatisfy(\.state.isFinished)
            AlertLayout(title: text.title, width: areFinished ? 487 : 446) {
                Text(text.text).fixedSize(horizontal: false, vertical: true)
            } footer: {
                if areFinished {
                    PromptFooter {
                        Button(items.count == 1 ? "Move file to Trash" : "Move files to Trash") { remove(movesFilesToTrash: true) }
                            .destructiveAction()
                    } buttons: {
                        Button("Cancel", action: closePrompt)
                        Button("Remove from list") { remove(movesFilesToTrash: false) }.mainAction()
                    }
                } else {
                    PromptFooter {
                        Button("Delete and remove") { remove(movesFilesToTrash: false) }.destructiveAction()
                        Button(items.count == 1 ? "Keep it" : "Keep them", action: closePrompt).mainAction()
                    }
                }
            }
            .escapeCloses(closePrompt)
        }
    }

    private func remove(movesFilesToTrash: Bool) {
        closePrompt()
        model.manager.remove(ids, movesFilesToTrash: movesFilesToTrash)
    }
}
