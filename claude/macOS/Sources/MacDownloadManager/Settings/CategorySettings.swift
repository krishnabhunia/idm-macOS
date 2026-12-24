import DownloadCore
import SwiftUI

struct CategorySettings: View {
    @Environment(AppModel.self) private var model
    @State private var selection: UUID?
    @State private var toDelete: DownloadCategory?

    var body: some View {
        let selected = model.manager.category(selection)
        let rows = model.manager.categories.map { SelectableRow(value: $0, isSelected: $0.id == selection) }
        Table(rows, selection: $selection) {
            TableColumn("Category") { row in
                Label {
                    Text(row.value.name).lineLimit(1)
                } icon: {
                    Image(systemName: row.value.symbol.systemImage).coloured(Theme.accent, unless: row.isSelected).frame(width: 18)
                }
            }
            .width(112)
            TableColumn("File types") { row in
                let types = row.value.fileTypes.joined(separator: " ")
                Text(types).lineLimit(1).help(types)
            }
            .width(min: 140, ideal: 190)
            TableColumn("Folder") { row in
                let folder = Format.path(row.value.folder)
                Text(folder).lineLimit(1).truncationMode(.middle).help(folder)
            }
            .width(min: 130, ideal: 165)
        }
        .tableStyle(.bordered)
        .frame(height: 200)
        .contextMenu(forSelectionType: UUID.self) { _ in } primaryAction: { ids in
            if let id = ids.first { model.open(.editCategory(id)) }
        }
        HStack(spacing: 8) {
            Button("New category…", systemImage: "plus") { model.open(.editCategory(nil)) }
            Button("Edit…") { model.open(.editCategory(selection)) }.disabled(selected == nil)
            Button("Delete…") { toDelete = selected }.disabled(selected == nil)
        }
        .sheet(item: $toDelete) { category in
            ConfirmSheet(title: "Delete \(category.name)?",
                         message: "New files of these types are saved in \(Format.path(.downloadsDirectory)). "
                             + "Files you already have stay where they are.",
                         deleteTitle: "Delete category") {
                model.manager.deleteCategory(category.id)
            }
        }
        Hint("Anything else is saved in \(Format.path(.downloadsDirectory)).")
    }
}

/// Makes or changes a category.
struct CategoryEditorView: View {
    @Environment(AppModel.self) private var model
    let id: UUID?

    var body: some View { CategoryForm(category: model.manager.category(id)) }
}

private struct CategoryForm: View {
    @Environment(AppModel.self) private var model
    @Environment(\.closePrompt) private var closePrompt
    private let category: DownloadCategory?
    @State private var name: String
    @State private var fileTypes: String
    /// As typed, so "~" is allowed.
    @State private var folder: String

    init(category: DownloadCategory?) {
        self.category = category
        self.name = category?.name ?? ""
        self.fileTypes = category?.fileTypes.joined(separator: " ") ?? ""
        self.folder = category.map { Format.path($0.folder) } ?? Self.usualFolder(for: "")
    }

    private var newName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var folderPath: String {
        (folder.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
    }

    var body: some View {
        AlertLayout(title: category == nil ? "New category" : "Edit category") {
            LabeledField("Name") { TextField("", text: $name).textFieldStyle(.roundedBorder) }
            LabeledField("File types") { TextField("", text: $fileTypes).textFieldStyle(.roundedBorder) }
            HStack(alignment: .bottom, spacing: 8) {
                LabeledField("Folder") { TextField("", text: $folder).textFieldStyle(.roundedBorder) }
                Button("Choose…") {
                    if let url = FolderPanel.choose(startingAt: URL(filePath: folderPath)) { folder = Format.path(url) }
                }
            }
        } footer: {
            PromptFooter {
                Button("Cancel") { closePrompt() }.keyboardShortcut(.cancelAction)
                Button(category == nil ? "Add category" : "Save category", action: save).mainAction()
                    .disabled(newName.isEmpty || !folderPath.hasPrefix("/"))
            }
        }
        // A new category gets a folder of the same name, until the user picks another one.
        .onChange(of: name) { old, new in
            if category == nil, folder == Self.usualFolder(for: old) { folder = Self.usualFolder(for: new) }
        }
    }

    private static func usualFolder(for name: String) -> String {
        let folderName = name.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-")
        return Format.path(.downloadsDirectory.appending(path: folderName))
    }

    private func save() {
        var new = category ?? DownloadCategory(name: newName, fileTypes: [], folder: .downloadsDirectory)
        new.name = newName
        new.fileTypes = fileTypes.lowercased().split { $0.isWhitespace || ",;*.".contains($0) }.map(String.init)
        new.folder = URL(filePath: folderPath, directoryHint: .isDirectory)
        model.manager.save(new)
        closePrompt()
    }
}
