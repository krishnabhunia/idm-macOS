import AppKit
import DownloadCore
import SwiftUI

/// A small field for a number. It takes effect on Return, or when the field is left, so "12" is never read as "1" first.
struct NumberBox: View {
    private let label: String
    @Binding private var value: Double
    private let range: ClosedRange<Double>
    private let decimals: Int
    private let width: CGFloat
    @State private var text: String
    @FocusState private var isFocused: Bool

    init(_ label: String, value: Binding<Double>, in range: ClosedRange<Double>, decimals: Int = 0, width: CGFloat = 56) {
        self.label = label
        self._value = value
        self.range = range
        self.decimals = decimals
        self.width = width
        self.text = Self.text(for: value.wrappedValue, decimals: decimals)
    }

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.roundedBorder)
            .frame(width: width)
            .focused($isFocused)
            .onSubmit(apply)
            .onChange(of: isFocused) { if !isFocused { apply() } }
            .onChange(of: value) { if !isFocused { text = Self.text(for: value, decimals: decimals) } }
            .onDisappear(perform: apply)
            .accessibilityLabel(label)
    }

    private func apply() {
        if let number = try? Double(text, format: .number) {
            let limited = min(max(number, range.lowerBound), range.upperBound)
            let new = decimals == 0 ? limited.rounded() : limited
            if new != value { value = new }
        }
        text = Self.text(for: value, decimals: decimals)
    }

    private static func text(for value: Double, decimals: Int) -> String {
        value.formatted(.number.grouping(.never).precision(.fractionLength(0...decimals)))
    }
}

/// A field for a time, always as "01:00" like everywhere else in the app.
struct ClockBox: View {
    let label: String
    @Binding var time: ClockTime

    var body: some View {
        DatePicker(label, selection: $time.pickerDate, displayedComponents: .hourAndMinute)
            .datePickerStyle(.field)
            .labelsHidden()
            .environment(\.locale, Locale(identifier: "en_GB"))
            .fixedSize()
            .accessibilityLabel(label)
    }
}

/// A field for host names, separated by commas.
struct HostListBox: View {
    @Binding private var hosts: [String]
    @State private var text: String

    init(_ hosts: Binding<[String]>) {
        self._hosts = hosts
        self.text = hosts.wrappedValue.joined(separator: ", ")
    }

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.roundedBorder)
            .onChange(of: text) { hosts = text.split { $0 == "," || $0.isWhitespace }.map(String.init) }
    }
}

/// The row of tabs under a title bar.
struct PaneTabs<Tab: Hashable>: View {
    struct Item {
        let tab: Tab
        let title: String
        var symbol: String?
    }
    let items: [Item]
    @Binding var selection: Tab

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.tab) { item in
                let isSelected = item.tab == selection
                Button { selection = item.tab } label: {
                    VStack(spacing: 3) {
                        if let symbol = item.symbol {
                            Image(systemName: symbol).font(.system(size: 17)).foregroundStyle(Theme.accent).frame(height: 20)
                        }
                        Text(item.title).fontWeight(isSelected ? .semibold : .regular)
                    }
                    .padding(.vertical, 6).padding(.horizontal, 10)
                    .frame(minWidth: item.symbol == nil ? 0 : 76)
                    .background(isSelected ? Theme.selection : Color.clear, in: .rect(cornerRadius: 7))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tabs")
    }
}

/// A box with a thin border around related choices.
struct CardBox<Content: View>: View {
    var title: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title { Text(title).fontWeight(.semibold).accessibilityAddTraits(.isHeader) }
            content
        }
        .padding(.vertical, 11).padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
    }
}

/// A short table that shows every row and is never scrolled. Longer lists use `Table`.
struct RowTable<Row: Identifiable, Cell: View>: View {
    /// The last column takes the space that is left.
    let columns: [(title: String, width: CGFloat)]
    let rows: [Row]
    @ViewBuilder let cell: (Row, Int) -> Cell

    var body: some View {
        VStack(spacing: 0) {
            line { Text(columns[$0].title).font(.system(size: 12, weight: .semibold)) }
                .padding(.vertical, 7)
                .background(Color.primary.opacity(0.08))
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                line { cell(row, $0) }
                    .padding(.vertical, 6)
                    .background(Color.primary.opacity(index.isMultiple(of: 2) ? 0 : 0.03))
                    .accessibilityElement(children: .contain)
            }
        }
        .clipShape(.rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
    }

    private func line<Item: View>(@ViewBuilder item: @escaping (Int) -> Item) -> some View {
        HStack(spacing: 0) {
            ForEach(columns.indices, id: \.self) { column in
                item(column)
                    .padding(.horizontal, 9)
                    .frame(width: column == columns.count - 1 ? nil : columns[column].width, alignment: .leading)
                    .frame(maxWidth: column == columns.count - 1 ? .infinity : nil, alignment: .leading)
            }
        }
    }
}

/// Asks before something is deleted. Return and Escape both keep it.
struct ConfirmSheet: View {
    let title: String
    let message: String
    let deleteTitle: String
    let delete: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        AlertLayout(title: title) {
            Text(message).fixedSize(horizontal: false, vertical: true)
        } footer: {
            PromptFooter {
                Button(deleteTitle) { delete(); dismiss() }.destructiveAction()
                Button("Keep it") { dismiss() }.mainAction()
            }
        }
        .onExitCommand { dismiss() }
    }
}

/// Red text under a field or above the buttons.
struct ProblemText: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).foregroundStyle(Theme.error).fixedSize(horizontal: false, vertical: true) }
}

@MainActor
enum FolderPanel {
    /// Nil when the user cancels.
    static func choose(startingAt folder: URL? = nil) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.directoryURL = folder
        return panel.runModal() == .OK ? panel.url : nil
    }
}

extension DownloadCategory.Symbol? {
    /// The icon beside a file or a category in these windows.
    var toolSymbol: String {
        switch self {
        case .compressed: "archivebox"
        case .documents: "doc.text"
        case .music: "music.note"
        case .programs: "square.grid.2x2"
        case .video: "play.rectangle"
        case .custom: "folder"
        case nil: "doc"
        }
    }
}

// MARK: Bindings to parts of the settings

extension Int {
    var asDouble: Double {
        get { Double(self) }
        set { self = Int(newValue) }
    }
}

extension Optional {
    /// The value, or `usual` until one is set.
    subscript(or usual: Wrapped) -> Wrapped {
        get { self ?? usual }
        set { self = newValue }
    }
}

extension Set {
    subscript(includes element: Element) -> Bool {
        get { contains(element) }
        set { if newValue { insert(element) } else { remove(element) } }
    }
}

extension ClockTime {
    /// This time on a day without a clock change.
    var pickerDate: Date {
        get { Calendar.current.date(from: DateComponents(year: 2001, month: 1, day: 1, hour: hour, minute: minute)) ?? .now }
        set {
            let parts = Calendar.current.dateComponents([.hour, .minute], from: newValue)
            self = ClockTime(parts.hour ?? 0, parts.minute ?? 0)
        }
    }
}
