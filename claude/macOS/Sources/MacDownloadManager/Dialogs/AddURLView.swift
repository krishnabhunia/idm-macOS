import AppKit
import DownloadCore
import SwiftUI

/// Board B4, "Add URL".
struct AddURLView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.closePrompt) private var closePrompt
    @State private var text = ""
    @State private var needsLogin = false
    @State private var userName = ""
    @State private var password = ""
    @State private var savesLogin = true
    @FocusState private var isURLFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            LabeledField("URL") {
                TextField("", text: $text, prompt: Text(verbatim: "https://")).focused($isURLFocused)
            }
            Toggle("This site needs a login", isOn: $needsLogin)
            if needsLogin {
                LoginFields(userName: $userName, password: $password, savesLogin: $savesLogin)
            }
            PromptFooter {
                Button("Cancel", action: closePrompt).keyboardShortcut(.cancelAction)
                Button("Continue", action: proceed).mainAction()
                    .disabled(DialogText.webURL(text) == nil || (needsLogin && userName.isEmpty))
            }
        }
        .dialogBody(width: 446)
        .defaultFocus($isURLFocused, true)
        .onAppear {
            if text.isEmpty, let copied = NSPasteboard.general.string(forType: .string),
               let url = DialogText.webURL(copied, addsScheme: false) {
                text = url.absoluteString
            }
        }
    }

    private func proceed() {
        guard let url = DialogText.webURL(text) else { return }
        let login = needsLogin ? Credential(userName: userName, password: password) : nil
        let manager = model.manager
        closePrompt()
        Task { await manager.propose(url, login: login, savesLogin: login != nil && savesLogin) }
    }
}
