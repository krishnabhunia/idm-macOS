import AppKit
import DownloadCore
import SwiftUI

/// Board B6, "Download finished".
struct FinishedView: View {
    let id: UUID
    @Environment(AppModel.self) private var model
    @Environment(\.closePrompt) private var closePrompt

    var body: some View {
        WhileExists(model.manager.item(id)) { item in
            let file = item.fileURL
            let isThere = FileManager.default.fileExists(atPath: file.path(percentEncoded: false))
            VStack(alignment: .leading, spacing: 13) {
                HStack(spacing: 12) {
                    FileKindIcon(category: model.manager.category(item.categoryID), size: 30)
                        .contentShape(.rect)
                        .onDrag { NSItemProvider(contentsOf: file) ?? NSItemProvider() }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.fileName).font(.system(size: 15, weight: .semibold)).lineLimit(2).textSelection(.enabled)
                        Hint(result(item))
                    }
                }
                VStack(alignment: .leading, spacing: 5) {
                    FactRow("From", item.url.host() ?? "", width: 70)
                    FactRow("Saved to", Format.path(item.folder), width: 70)
                }
                if isThere {
                    Hint("Drag the icon to copy the file somewhere else.")
                } else {
                    Text("The file is no longer in this folder.").foregroundStyle(Theme.error)
                }
                Toggle("Don’t show this window again", isOn: Binding(
                    get: { !model.manager.settings.showsFinishedWindow },
                    set: { model.manager.settings.showsFinishedWindow = !$0 }
                ))
                PromptFooter {
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([file])
                        closePrompt()
                    }
                    .disabled(!isThere)
                    Button("Open") {
                        NSWorkspace.shared.open(file)
                        closePrompt()
                    }
                    .mainAction().disabled(!isThere)
                }
            }
            .dialogBody(width: 377)
            .escapeCloses(closePrompt)
        }
    }

    /// "412 MB in 1 min 4 s"
    private func result(_ item: DownloadItem) -> String {
        let size = Format.size(item.totalBytes ?? item.receivedBytes)
        return item.activeSeconds > 0 ? "\(size) in \(Format.time(item.activeSeconds))" : size
    }
}
