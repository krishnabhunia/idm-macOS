import AppKit
import DownloadCore
import SwiftUI

/// Shows its content while the value is there, and closes the window when it is gone:
/// the download was removed in another window, or the question no longer applies.
struct WhileExists<Value, Content: View>: View {
    private let value: Value?
    private let content: (Value) -> Content
    @Environment(\.closePrompt) private var closePrompt

    init(_ value: Value?, @ViewBuilder content: @escaping (Value) -> Content) {
        self.value = value
        self.content = content
    }

    var body: some View {
        VStack(spacing: 0) {
            if let value { content(value) }
        }
        .onChange(of: value == nil, initial: true) { _, isGone in
            // Later, because the window may still be opening.
            if isGone { Task { closePrompt() } }
        }
    }
}

/// User name, password and "Save this login in Keychain", as on boards B4 and B13.
struct LoginFields: View {
    @Binding var userName: String
    @Binding var password: String
    @Binding var savesLogin: Bool
    @FocusState private var isPasswordFocused: Bool

    var body: some View {
        HStack(alignment: .bottom, spacing: 10) {
            LabeledField("User name") { TextField("", text: $userName) }
            LabeledField("Password") { SecureField("", text: $password).focused($isPasswordFocused) }
        }
        // A saved user name is filled in already.
        .onAppear { if !userName.isEmpty { isPasswordFocused = true } }
        Toggle("Save this login in Keychain", isOn: $savesLogin)
    }
}

/// The "Save as" folder question.
enum DownloadFolderPanel {
    @MainActor static func choose(from folder: URL) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = folder
        panel.prompt = "Choose"
        return panel.runModal() == .OK ? panel.url : nil
    }
}

extension View {
    /// The inside of a window with a title bar.
    func dialogBody(width: CGFloat) -> some View {
        padding(EdgeInsets(top: 14, leading: 16, bottom: 16, trailing: 16))
            .frame(width: width, alignment: .leading)
            .textFieldStyle(.roundedBorder)
            .monospacedDigit()
    }

    /// Escape chooses the safe answer in windows without a Cancel button.
    func escapeCloses(_ close: @escaping @MainActor () -> Void) -> some View {
        background {
            Button("Close", action: close).keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true)
        }
    }
}

extension Text {
    /// A sentence with the file name in bold.
    init(_ sentence: String, emphasising name: String) {
        var text = AttributedString(sentence)
        if let range = text.range(of: name) { text[range].inlinePresentationIntent = .stronglyEmphasized }
        self.init(text)
    }
}

/// The outline icon beside a file, from its category.
struct FileKindIcon: View {
    let category: DownloadCategory?
    var size: CGFloat = 24

    var body: some View {
        Image(systemName: name).font(.system(size: size, weight: .light)).foregroundStyle(Theme.accent)
            .frame(width: size * 1.25, height: size * 1.25).accessibilityHidden(true)
    }

    private var name: String {
        switch category?.symbol {
        case .compressed: "archivebox"
        case .documents: "doc.text"
        case .music: "music.note"
        case .programs: "square.grid.2x2"
        case .video: "film"
        case .custom: "folder"
        case nil: "doc"
        }
    }
}
