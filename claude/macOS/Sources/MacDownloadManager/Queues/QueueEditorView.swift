import DownloadCore
import SwiftUI

/// Makes a queue, or renames one.
struct QueueEditorView: View {
    @Environment(AppModel.self) private var model
    let id: UUID?

    var body: some View {
        QueueNameForm(queue: id.flatMap { model.manager.queue($0) })
    }
}

private struct QueueNameForm: View {
    @Environment(AppModel.self) private var model
    @Environment(\.closePrompt) private var closePrompt
    private let queue: DownloadQueue?
    @State private var name: String

    init(queue: DownloadQueue?) {
        self.queue = queue
        self.name = queue?.name ?? ""
    }

    private var newName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isTaken: Bool {
        model.manager.queues.contains { $0.id != queue?.id && $0.name.caseInsensitiveCompare(newName) == .orderedSame }
    }

    var body: some View {
        AlertLayout(title: queue == nil ? "New queue" : "Rename queue") {
            LabeledField("Name") { TextField("", text: $name).textFieldStyle(.roundedBorder) }
            if isTaken { ProblemText("There is already a queue with this name.") }
        } footer: {
            PromptFooter {
                Button("Cancel") { closePrompt() }.keyboardShortcut(.cancelAction)
                Button(queue == nil ? "Create queue" : "Rename", action: save).mainAction()
                    .disabled(newName.isEmpty || isTaken)
            }
        }
    }

    private func save() {
        if let queue {
            model.manager[queue: queue.id].name = newName
        } else {
            model.manager.addQueue(named: newName)
        }
        closePrompt()
    }
}
