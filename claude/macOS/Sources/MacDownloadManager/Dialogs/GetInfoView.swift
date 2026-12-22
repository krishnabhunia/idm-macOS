import DownloadCore
import SwiftUI

/// Board B15, Get Info.
struct GetInfoView: View {
    let id: UUID
    @Environment(AppModel.self) private var model
    @Environment(\.closePrompt) private var closePrompt
    // Nil until edited, so the window keeps showing the current values.
    @State private var editedURL: String?
    @State private var editedNote: String?

    var body: some View {
        WhileExists(model.manager.item(id)) { item in
            let url = editedURL ?? item.url.absoluteString
            let note = editedNote ?? item.note
            VStack(alignment: .leading, spacing: 13) {
                LabeledField("URL") {
                    TextField("", text: Binding(get: { url }, set: { editedURL = $0 }))
                }
                .disabled(item.state.isActive)
                VStack(alignment: .leading, spacing: 5) {
                    FactRow("Status", DialogText.status(item), width: 112)
                    FactRow("Size", DialogText.size(item), width: 112)
                    FactRow("Found on", DialogText.foundOn(item.context) ?? "Not known", width: 112)
                    FactRow("Folder", Format.path(item.folder), width: 112)
                    FactRow("Login", model.manager.logins.first { $0.id == item.loginID }?.userName ?? "None", width: 112)
                    FactRow("Added", Format.date(item.dateAdded), width: 112)
                    FactRow("Last try", item.lastTry.map { Format.date($0) } ?? "Not tried yet", width: 112)
                }
                LabeledField("Description") {
                    TextField("", text: Binding(get: { note }, set: { editedNote = $0 }))
                }
                PromptFooter {
                    Button("Cancel", action: closePrompt).keyboardShortcut(.cancelAction)
                    Button("Save") { save(item, url: url, note: note) }.mainAction().disabled(DialogText.webURL(url) == nil)
                }
            }
            .dialogBody(width: 461)
        }
    }

    private func save(_ item: DownloadItem, url: String, note: String) {
        // The address of a running download cannot change.
        let newURL = item.state.isActive ? item.url : DialogText.webURL(url) ?? item.url
        model.manager.edit(id, url: newURL, note: note)
        closePrompt()
    }
}
