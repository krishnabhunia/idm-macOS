import SwiftUI
import AppKit
import IDMCore

struct Panel<Content: View>: View {
    let title: String
    var origin: String?
    let onClose: () -> Void
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 14)).foregroundColor(.red)
                }.buttonStyle(.plain).accessibilityLabel("Close \(title)")
                Text(title).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if let origin {
                    Label(origin, systemImage: "globe").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12).frame(height: 36)
            .background(Color.idm.opacity(0.09))
            content()
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.35)))
        .shadow(color: .black.opacity(0.12), radius: 9, y: 5)
    }
}

struct FileInfo: View {
    @ObservedObject var model: Manager
    let form: FilePrompt
    @State private var address = ""
    @State private var kind = Category.compressed
    @State private var path = ""
    @State private var note = ""
    @State private var remember = true
    @State private var problem: String?
    @State private var pathEdited = false
    @State private var detectedSize: Int64?
    @FocusState private var editingURL: Bool

    private var source: URL? { IDMCore.Link.parse(address) }
    private var title: String { form.repair == nil ? "Download file info" : "Update download link" }

    var body: some View {
        Panel(title: title, origin: form.request?.browser, onClose: model.dismissPrompt) {
            VStack(alignment: .leading, spacing: 11) {
                field("URL") {
                    TextField("https://…", text: $address)
                        .autocorrectionDisabled().focused($editingURL)
                        .onChange(of: address) { _ in
                            problem = nil
                            if !pathEdited && form.repair == nil { suggest() }
                        }
                        .onSubmit { submit(nil) }
                }
                field("Category") {
                    Picker("Category", selection: Binding(get: { kind }, set: { newKind in
                        kind = newKind
                        let name = (path as NSString).lastPathComponent
                        if !name.isEmpty { suggestPath(name) }
                    })) {
                        ForEach(Category.allCases, id: \.self) { value in Text(value.rawValue).tag(value) }
                    }.labelsHidden().frame(maxWidth: .infinity)
                }
                field("Save as") {
                    HStack {
                        TextField("Destination path", text: Binding(get: { path }, set: {
                            path = $0; pathEdited = true
                        }))
                        Button("Choose…", action: choose)
                    }
                }
                field("Description") { TextField("Optional", text: $note) }
                Toggle("Remember this folder for \(kind.rawValue)", isOn: $remember)
                Divider()
                Label(Format.size(detectedSize), systemImage: kind.symbol).fontWeight(.semibold)
                if let request = form.request {
                    Text("If you cancel, \(request.browser) will download this file instead.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let problem { Text(problem).foregroundColor(.red).fixedSize(horizontal: false, vertical: true) }
                HStack {
                    Spacer(minLength: 0)
                    if form.repair == nil {
                        Menu("Download later") {
                            Button("Main queue") { submit("Main") }
                            Button("Night queue") { submit("Night") }
                        }.fixedSize()
                    }
                    Button("Cancel", action: model.dismissPrompt).keyboardShortcut(.cancelAction)
                    Button(form.repair == nil ? "Start download" : "Retry download") { submit(nil) }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }
            }.padding(16)
        }
        .controlSize(.regular).textFieldStyle(.roundedBorder)
        .onAppear {
            address = form.url?.absoluteString ?? ""
            editingURL = form.request == nil
            if let old = form.repair {
                kind = old.category
                note = old.note
                path = old.destination.path
                pathEdited = true
            } else { suggest() }
        }
        .task(id: address) { await readSize() }
    }

    private func field<V: View>(_ label: String, @ViewBuilder _ view: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).foregroundStyle(.secondary)
            view()
        }
    }

    private func suggest() {
        guard let source else { return }
        let name = IDMCore.Link.fileName(source == form.url ? form.request?.filename : nil, url: source)
        kind = Category.detect(name)
        suggestPath(name)
    }

    private func suggestPath(_ name: String) {
        let proposed = model.library.folder(for: kind).appendingPathComponent(name)
        path = model.library.available(proposed).path
    }

    private func choose() {
        let dialog = NSSavePanel()
        dialog.title = "Choose download destination"
        dialog.canCreateDirectories = true
        dialog.directoryURL = model.library.folder(for: kind)
        dialog.nameFieldStringValue = (path as NSString).lastPathComponent
        if dialog.runModal() == .OK, let url = dialog.url {
            path = url.path
            pathEdited = true
        }
    }

    private func submit(_ queue: String?) {
        guard let source else { problem = "Enter an HTTP or HTTPS URL without an embedded login."; return }
        let expanded = (path as NSString).expandingTildeInPath
        let name = (expanded as NSString).lastPathComponent
        guard expanded.hasPrefix("/"), !expanded.hasSuffix("/"), !["", ".", ".."].contains(name) else {
            problem = "Choose a folder and file name under Save as."
            return
        }
        var draft = form
        draft.size = detectedSize
        problem = model.accept(draft, source: source, destination: URL(fileURLWithPath: expanded).standardizedFileURL,
                               category: kind, note: note, remember: remember, queue: queue)
    }

    private func readSize() async {
        detectedSize = source == form.url ? form.size : nil
        // Don't send partial URLs while someone is typing and don't reissue browser requests.
        guard form.request == nil, detectedSize == nil, let url = source, url == form.url else { return }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.httpMethod = "HEAD"
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        guard let (_, response) = try? await session.data(for: request), !Task.isCancelled,
              let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              response.expectedContentLength >= 0 else { return }
        detectedSize = response.expectedContentLength
    }
}
