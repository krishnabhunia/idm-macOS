import DownloadCore
import SwiftUI

struct LoginSettings: View {
    @Environment(AppModel.self) private var model
    @State private var selection: UUID?
    @State private var problem: String?

    var body: some View {
        let isSelected = model.manager.logins.contains { $0.id == selection }
        Table(model.manager.logins, selection: $selection) {
            TableColumn("Site or folder") { login in Text(login.pattern).lineLimit(1).help(login.pattern) }
                .width(min: 150, ideal: 250)
            TableColumn("User name") { login in Text(login.userName).lineLimit(1) }
            TableColumn("Password") { _ in Text("••••••••").accessibilityLabel("Hidden") }
        }
        .tableStyle(.bordered)
        .frame(height: 150)
        .contextMenu(forSelectionType: UUID.self) { _ in } primaryAction: { ids in
            if let id = ids.first { model.open(.editLogin(id)) }
        }
        HStack(spacing: 8) {
            Button("New…", systemImage: "plus") { model.open(.editLogin(nil)) }
            Button("Edit…") { model.open(.editLogin(selection)) }.disabled(!isSelected)
            Button("Remove", action: remove).disabled(!isSelected)
        }
        if let problem { ProblemText(problem) }
        Hint("Passwords are kept in your macOS Keychain, never in this app’s own files. The most specific match is used.")
        Hint("After you install a new build, macOS may ask you to allow access again. Choose Always Allow.")
    }

    private func remove() {
        guard let selection else { return }
        do {
            try model.manager.deleteLogin(selection)
            problem = nil
        } catch {
            problem = "The login couldn’t be removed from Keychain: \(error.localizedDescription)"
        }
    }
}

/// Makes or changes a site login.
struct LoginEditorView: View {
    @Environment(AppModel.self) private var model
    let id: UUID?

    var body: some View { LoginForm(login: model.manager.logins.first { $0.id == id }) }
}

private struct LoginForm: View {
    @Environment(AppModel.self) private var model
    @Environment(\.closePrompt) private var closePrompt
    private let login: SiteLogin?
    @State private var site: String
    @State private var userName: String
    @State private var password = ""
    @State private var problem: String?

    init(login: SiteLogin?) {
        self.login = login
        self.site = login?.pattern ?? ""
        self.userName = login?.userName ?? ""
    }

    /// "files.example.org" for "https://files.example.org/". "http://" stays: without it the login is only sent encrypted.
    private var pattern: String {
        let isHTTP = site.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("http://")
        let text = site.withoutScheme
        guard !text.isEmpty else { return "" }
        return (isHTTP ? "http://" : "") + (text.hasSuffix("/") ? String(text.dropLast()) : text)
    }

    var body: some View {
        AlertLayout(title: login == nil ? "New site login" : "Edit site login") {
            LabeledField("Site or folder") { TextField("", text: $site).textFieldStyle(.roundedBorder) }
            HStack(spacing: 10) {
                LabeledField("User name") { TextField("", text: $userName).textFieldStyle(.roundedBorder) }
                LabeledField("Password") {
                    SecureField("", text: $password, prompt: login == nil ? nil : Text("Not changed")).textFieldStyle(.roundedBorder)
                }
            }
            if let problem { ProblemText(problem) }
        } footer: {
            PromptFooter {
                Button("Cancel") { closePrompt() }.keyboardShortcut(.cancelAction)
                Button("Save login", action: save).mainAction()
                    .disabled(pattern.isEmpty || pattern.contains(" ") || userName.isEmpty)
            }
        }
    }

    private func save() {
        let new = SiteLogin(id: login?.id ?? UUID(), pattern: pattern, userName: userName)
        do {
            // Nil leaves the saved password as it is.
            try model.manager.save(new, password: login != nil && password.isEmpty ? nil : password)
            closePrompt()
        } catch {
            problem = "The password couldn’t be saved in Keychain: \(error.localizedDescription)"
        }
    }
}
