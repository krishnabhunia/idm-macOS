import DownloadCore
import SwiftUI

/// Adds files whose URLs differ only in a number or a letter.
struct NumberedURLsView: View {
    private enum Kind: String, CaseIterable, Identifiable {
        case numbers = "Numbers", letters = "Letters"
        var id: String { rawValue }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.closePrompt) private var closePrompt
    @State private var pattern = ""
    @State private var kind = Kind.numbers
    @State private var from = "1"
    @State private var to = "10"
    @State private var digits = "2"
    @State private var categoryID: UUID?
    @State private var pickedCategory = false
    @State private var start = BatchStart.queue(DownloadQueue.mainID)

    var body: some View {
        let result = urls()
        let found = (try? result.get()) ?? []
        let suggested = found.first.flatMap { model.manager.batchEntry(for: $0).categoryID }
        VStack(alignment: .leading, spacing: 13) {
            LabeledField("URL with a * where the number goes") {
                TextField("", text: $pattern, prompt: Text(verbatim: "https://")).textFieldStyle(.roundedBorder)
            }
            HStack(alignment: .bottom, spacing: 10) {
                LabeledField("Replace * with") {
                    Picker("", selection: $kind) { ForEach(Kind.allCases) { Text($0.rawValue).tag($0) } }.labelsHidden()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                small("From", $from)
                small("To", $to)
                small("Digits", $digits).disabled(kind == .letters)
            }
            preview(result)
            HStack(spacing: 10) {
                LabeledField("Category") {
                    Picker("", selection: $categoryID) {
                        ForEach(model.manager.categories) { Text($0.name).tag(UUID?.some($0.id)) }
                        Text("No category").tag(UUID?.none)
                    }
                    .labelsHidden()
                }
                LabeledField("Add to") { BatchStartPicker(selection: $start) }
            }
            PromptFooter {
                Hint(countText(found.count))
            } buttons: {
                Button("Cancel") { closePrompt() }.keyboardShortcut(.cancelAction)
                Button(BatchStartPicker.addTitle(found.count)) { add(found) }.mainAction().disabled(found.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 580)
        .onChange(of: kind) {
            from = kind == .numbers ? "1" : "a"
            to = kind == .numbers ? "10" : "z"
        }
        // The category follows the file type until the user picks another one.
        .onChange(of: suggested) { if !pickedCategory, !found.isEmpty { categoryID = suggested } }
        .onChange(of: categoryID) { if categoryID != suggested { pickedCategory = true } }
    }

    private func small(_ label: String, _ text: Binding<String>) -> some View {
        LabeledField(label) { TextField("", text: text).textFieldStyle(.roundedBorder) }.frame(width: 80)
    }

    private func urls() -> Result<[URL], NumberedPattern.Problem> {
        let range: NumberedPattern.Range
        switch kind {
        case .numbers:
            guard let first = Int(from), let last = Int(to), first >= 0, last >= 0 else { return .failure(.emptyRange) }
            range = .numbers(from: first, to: last, digits: min(max(Int(digits) ?? 1, 1), 18))
        case .letters:
            guard let first = from.first, let last = to.first, from.count == 1, to.count == 1 else { return .failure(.emptyRange) }
            range = .letters(from: first, to: last)
        }
        return NumberedPattern(pattern: pattern.trimmingCharacters(in: .whitespacesAndNewlines), range: range).urls()
    }

    @ViewBuilder private func preview(_ result: Result<[URL], NumberedPattern.Problem>) -> some View {
        switch result {
        case .success(let urls):
            let shown = urls.count > 3 ? [urls[0], urls[1], urls[urls.count - 1]] : urls
            RowTable(columns: [("File", 175), ("URL", 0)],
                     rows: shown.enumerated().map { PreviewRow(id: $0.offset, url: $0.element) }) { row, column in
                Text(column == 0 ? model.manager.batchEntry(for: row.url).fileName : row.address)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            }
        case .failure(let problem):
            Group {
                if pattern.isEmpty { Hint("The first and last files appear here.") } else { ProblemText(problem.message(kind == .letters)) }
            }
            .frame(maxWidth: .infinity, minHeight: 60)
        }
    }

    private struct PreviewRow: Identifiable {
        let id: Int
        let url: URL
        /// Without "https://"
        var address: String { url.absoluteString.replacing(/^https?:\/\//, with: "") }
    }

    private func countText(_ count: Int) -> String {
        switch count {
        case 0: ""
        case 1: "1 file"
        case 2...3: "\(count) files"
        default: "\(count) files, first two and last shown"
        }
    }

    private func add(_ urls: [URL]) {
        let entries = urls.map { url in
            var entry = model.manager.batchEntry(for: url)
            entry.categoryID = categoryID
            return entry
        }
        model.manager.addBatch(entries, folder: nil, categoryID: categoryID, start: start)
        closePrompt()
    }
}

private extension NumberedPattern.Problem {
    func message(_ usesLetters: Bool) -> String {
        switch self {
        case .noStar: "Put exactly one * in the URL, where the number goes."
        case .notAURL: "This isn’t a web address. It has to start with http:// or https://."
        case .emptyRange: usesLetters ? "Type one letter in From and one in To, for example a and z."
            : "Type a whole number in From and in To, for example 1 and 12."
        case .tooMany(let limit): "This range has more than \(limit.formatted()) files. Choose a smaller one."
        }
    }
}

/// "Add to" in the batch windows.
struct BatchStartPicker: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: BatchStart

    var body: some View {
        Picker("", selection: $selection) {
            ForEach(model.manager.queues) { Text($0.name).tag(BatchStart.queue($0.id)) }
            Text("No queue, start now").tag(BatchStart.now)
        }
        .labelsHidden()
    }

    static func addTitle(_ count: Int) -> String { count == 1 ? "Add 1 file" : "Add \(count) files" }
}
