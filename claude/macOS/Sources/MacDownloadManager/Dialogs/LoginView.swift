import DownloadCore
import SwiftUI

enum LoginTarget: Hashable {
    /// The server asked while "Download file info" was checking.
    case pending(UUID)
    case download(UUID)
}

/// Board B13, "files.example.org needs a login".
struct LoginView: View {
    let target: LoginTarget
    @Environment(AppModel.self) private var model
    @Environment(\.closePrompt) private var closePrompt
    @State private var userName: String?
    @State private var password = ""
    @State private var savesLogin = true
    @State private var isChecking = false
    /// The server refused what was typed here.
    @State private var wasRefused = false
    @State private var isDecided = false

    private struct File { var name: String; var url: URL; var savedLogin: SiteLogin? }

    private var manager: DownloadManager { model.manager }
    private var file: File? {
        switch target {
        case .pending(let id):
            guard let pending = manager.pending.first(where: { $0.id == id }) else { return nil }
            return File(name: pending.fileName, url: pending.url, savedLogin: manager.logins.best(for: pending.url))
        case .download(let id):
            guard let item = manager.item(id) else { return nil }
            return File(name: item.fileName, url: item.url, savedLogin: manager.logins.first { $0.id == item.loginID })
        }
    }

    var body: some View {
        WhileExists(file) { file in
            let user = userName ?? file.savedLogin?.userName ?? ""
            AlertLayout(title: "\(file.url.host() ?? "This site") needs a login", width: 460) {
                Text(sentence(file), emphasising: file.name).fixedSize(horizontal: false, vertical: true)
                LoginFields(userName: Binding(get: { user }, set: { userName = $0 }), password: $password, savesLogin: $savesLogin)
            } footer: {
                PromptFooter {
                    if isChecking { ProgressView().controlSize(.small).accessibilityLabel("Checking the login") }
                } buttons: {
                    Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                    Button("Log in") { logIn(Credential(userName: user, password: password)) }.mainAction()
                        .disabled(user.isEmpty || isChecking)
                }
            }
            .textFieldStyle(.roundedBorder)
        }
        // The same link was clicked in the browser, which sent its cookies: the login is no longer needed.
        .onChange(of: isAnswered) { _, isAnswered in
            if isAnswered, case .pending(let id) = target { showFileInfo(id) }
        }
        .onDisappear { if case .pending(let id) = target, !isDecided { manager.discard(id) } }
    }

    private var isAnswered: Bool {
        guard case .pending(let id) = target, let pending = manager.pending.first(where: { $0.id == id }) else { return false }
        return !pending.isChecking && pending.problem == nil
    }

    private func showFileInfo(_ id: UUID) {
        guard !isDecided else { return }
        isDecided = true
        // First close: both windows belong to the same pending download, so they share one window key.
        closePrompt()
        model.open(.fileInfo(pending: id))
    }

    private func sentence(_ file: File) -> String {
        if wasRefused { return "The server refused this login for \(file.name)." }
        if file.savedLogin != nil { return "The server refused the saved login for \(file.name)." }
        return "The server wants a user name and password for \(file.name)."
    }

    private func cancel() {
        if case .pending(let id) = target {
            isDecided = true
            manager.discard(id)
        }
        closePrompt()
    }

    private func logIn(_ credential: Credential) {
        switch target {
        case .download(let id):
            manager.provideLogin(credential, for: id, saves: savesLogin)
            closePrompt()
        case .pending(let id):
            isChecking = true
            Task {
                await manager.retryCheck(id, login: credential, savesLogin: savesLogin)
                isChecking = false
                guard let pending = manager.pending.first(where: { $0.id == id }) else { return }
                if case .loginRefused = pending.problem {
                    wasRefused = true
                    password = ""
                } else {
                    showFileInfo(id)
                }
            }
        }
    }
}
