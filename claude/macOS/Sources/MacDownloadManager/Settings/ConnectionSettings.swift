import DownloadCore
import SwiftUI

struct ConnectionSettings: View {
    @Environment(AppModel.self) private var model
    @State private var selection: UUID?

    var body: some View {
        @Bindable var manager = model.manager
        let isSelected = manager.settings.serverRules.contains { $0.id == selection }
        HStack(spacing: 8) {
            Text("Connections for each file")
            ConnectionsPicker(selection: $manager.settings.connections).frame(width: 70)
        }
        HStack(spacing: 8) {
            Text("Downloads at the same time, outside queues")
            NumberBox("Downloads at the same time", value: $manager.settings.simultaneousOutsideQueues.asDouble, in: 1...50)
        }
        Text("Different number for some servers").fontWeight(.semibold).accessibilityAddTraits(.isHeader)
        Table(manager.settings.serverRules, selection: $selection) {
            TableColumn("Server") { rule in Text(rule.host).lineLimit(1) }.width(min: 200, ideal: 330)
            TableColumn("Connections") { rule in Text("\(rule.connections)") }
        }
        .tableStyle(.bordered)
        .frame(height: 130)
        .contextMenu(forSelectionType: UUID.self) { _ in } primaryAction: { ids in
            if let id = ids.first { model.open(.editServerRule(id)) }
        }
        HStack(spacing: 8) {
            Button("Add…", systemImage: "plus") { model.open(.editServerRule(nil)) }
            Button("Edit…") { model.open(.editServerRule(selection)) }.disabled(!isSelected)
            Button("Remove") { manager.settings.serverRules.removeAll { $0.id == selection } }.disabled(!isSelected)
        }
        HStack(spacing: 8) {
            Text("If a connection drops, wait")
            NumberBox("Seconds before retry", value: $manager.settings.secondsBeforeRetry.asDouble, in: 1...3600)
            Text("seconds and try again")
        }
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Keep the Mac awake while files are downloading", isOn: $manager.settings.keepsMacAwake)
            Hint("Closing the lid, choosing Sleep or a low battery still puts the Mac to sleep. Downloads continue when it wakes.")
                .padding(.leading, 24)
        }
    }
}

private struct ConnectionsPicker: View {
    @Binding var selection: Int

    var body: some View {
        Picker("Connections", selection: $selection) {
            ForEach(Set([1, 2, 4, 6, 8, selection]).sorted(), id: \.self) { Text("\($0)").tag($0) }
        }
        .labelsHidden()
    }
}

/// Another number of connections for one server.
struct ServerRuleEditorView: View {
    @Environment(AppModel.self) private var model
    let id: UUID?

    var body: some View { ServerRuleForm(rule: model.manager.settings.serverRules.first { $0.id == id }) }
}

private struct ServerRuleForm: View {
    @Environment(AppModel.self) private var model
    @Environment(\.closePrompt) private var closePrompt
    private let rule: ServerRule?
    @State private var server: String
    @State private var connections: Int

    init(rule: ServerRule?) {
        self.rule = rule
        self.server = rule?.host ?? ""
        self.connections = rule?.connections ?? 4
    }

    /// Only the host, also when a whole URL was pasted.
    private var host: String {
        server.withoutScheme.prefix { $0 != "/" && $0 != ":" }.lowercased()
    }

    var body: some View {
        AlertLayout(title: "Connections for a server") {
            HStack(spacing: 10) {
                LabeledField("Server") { TextField("", text: $server).textFieldStyle(.roundedBorder) }
                LabeledField("Connections") { ConnectionsPicker(selection: $connections) }.frame(width: 110)
            }
        } footer: {
            PromptFooter {
                Button("Cancel") { closePrompt() }.keyboardShortcut(.cancelAction)
                Button(rule == nil ? "Add server" : "Save server", action: save).mainAction()
                    .disabled(host.isEmpty || host.contains(" "))
            }
        }
    }

    private func save() {
        let new = ServerRule(id: rule?.id ?? UUID(), host: host, connections: connections)
        var rules = model.manager.settings.serverRules
        // A server has one number: a second entry for the same host replaces the first.
        rules.removeAll { $0.host == new.host && $0.id != new.id }
        if let index = rules.firstIndex(where: { $0.id == new.id }) { rules[index] = new } else { rules.append(new) }
        model.manager.settings.serverRules = rules
        closePrompt()
    }
}

extension String {
    /// "files.example.org/a" for "https://files.example.org/a". Spaces around it are dropped too.
    var withoutScheme: String {
        trimmingCharacters(in: .whitespacesAndNewlines).replacing(/^[A-Za-z]+:\/\//, with: "")
    }
}
