import SwiftUI

/// The bottom row of a window: an optional leading part, then buttons with the main one last.
struct PromptFooter<Leading: View, Buttons: View>: View {
    @ViewBuilder var leading: Leading
    @ViewBuilder var buttons: Buttons

    var body: some View {
        VStack(spacing: 13) {
            Divider()
            HStack(spacing: 8) {
                leading
                Spacer(minLength: 8)
                buttons
            }
        }
    }
}

extension PromptFooter where Leading == EmptyView {
    init(@ViewBuilder buttons: () -> Buttons) { self.init(leading: { EmptyView() }, buttons: buttons) }
}

/// A question or a problem, without window buttons. Every alert-style prompt uses it.
struct AlertLayout<Content: View, Footer: View>: View {
    let title: String
    var width: CGFloat = 400
    @ViewBuilder var content: Content
    @ViewBuilder var footer: Footer

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(title).font(.system(size: 15, weight: .bold)).fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            content
            footer
        }
        .padding(18)
        .frame(width: width, alignment: .leading)
    }
}

/// The amber box on boards B4 and B7.
struct WarningBox: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.warning)
        }
        .padding(.vertical, 10).padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.warningBackground, in: .rect(cornerRadius: 8))
    }
}

/// Grey helper text.
struct Hint: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true) }
}

/// A label above a field, as on the boards.
struct LabeledField<Content: View>: View {
    let label: String
    @ViewBuilder var content: Content
    init(_ label: String, @ViewBuilder content: () -> Content) { self.label = label; self.content = content() }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).foregroundStyle(Theme.secondaryText).accessibilityHidden(true)
            content.accessibilityLabel(label)
        }
    }
}

/// "From   releases.ubuntu.com"
struct FactRow: View {
    let name: String
    let value: String
    var width: CGFloat = 92
    var tint: Color?
    init(_ name: String, _ value: String, width: CGFloat = 92, tint: Color? = nil) {
        self.name = name; self.value = value; self.width = width; self.tint = tint
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(name).foregroundStyle(Theme.secondaryText).frame(width: width, alignment: .leading)
            Text(value).foregroundStyle(tint ?? .primary).fontWeight(tint == nil ? .regular : .semibold)
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The flat green bar.
struct FlatProgressBar: View {
    /// Nil shows an empty track.
    let fraction: Double?
    var height: CGFloat = 14
    var fill = Theme.accentFill
    /// In a selected row of a table, which can be as green as the bar.
    var isSelected = false

    var body: some View {
        GeometryReader { space in
            ZStack(alignment: .leading) {
                if isSelected { Rectangle().opacity(0.3) } else { Theme.track }
                Rectangle().coloured(fill, unless: isSelected)
                    .frame(width: space.size.width * min(1, max(0, fraction ?? 0)))
            }
        }
        .frame(height: height)
        .clipShape(.rect(cornerRadius: min(4, height / 2)))
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue(fraction.map { "\(Int($0 * 100)) percent" } ?? "Unknown")
    }
}

/// A row of a table that also knows whether it is selected, so that the table draws it again when that changes.
struct SelectableRow<Value: Identifiable>: Identifiable {
    let value: Value
    let isSelected: Bool
    var id: Value.ID { value.id }
}

extension View {
    /// A selected row can be dark green or grey. What has no colour of its own takes the colour that macOS gives to the row's text.
    /// (`backgroundProminence` stayed `.standard` in a selected row on macOS 27.)
    @ViewBuilder func coloured(_ color: Color, unless isSelected: Bool) -> some View {
        if isSelected { self } else { foregroundStyle(color) }
    }
    /// A menu that fills its place. On its own, a menu is only as wide as its text.
    func wideMenu() -> some View { labelsHidden().buttonSizing(.flexible) }
    /// The filled button of a window. Return presses it.
    func mainAction() -> some View { buttonStyle(.borderedProminent).tint(Theme.accentFill).keyboardShortcut(.defaultAction) }
    /// A button that throws something away. Never the default.
    func destructiveAction() -> some View { buttonStyle(.bordered).foregroundStyle(Theme.error) }
}
