import DownloadCore
import SwiftUI

struct BrowserSettings: View {
    @Environment(AppModel.self) private var model
    @State private var testing: BrowserKind?
    @State private var tested: BrowserKind?

    var body: some View {
        @Bindable var manager = model.manager
        // The state changes in the browser, outside this app, so it is read again every second.
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let states = BrowserKind.allCases.map { BrowserState(browser: $0, status: model.browsers.status(of: $0)) }
            RowTable(columns: [("Browser", 156), ("Status", 197), ("Action", 0)], rows: states) { state, column in
                switch column {
                // As high as a button, for a row without one.
                case 0: Text(state.browser.rawValue).frame(minHeight: 24)
                case 1: Text(title(state)).fontWeight(.semibold).foregroundStyle(tint(state.status))
                default: action(state)
                }
            }
        }
        CardBox(title: "What to send here") {
            Toggle("Downloads of the file types in Categories", isOn: $manager.settings.capturesCategoryTypes)
            HStack(spacing: 8) {
                Text("Skip files smaller than")
                NumberBox("Smallest size to capture, in megabytes", value: $manager.settings.smallestCaptureMB.asDouble,
                          in: 0...100_000, width: 64)
                Text("MB")
            }
            Toggle("Show the “Download this video” button", isOn: $manager.settings.showsVideoButton)
        }
        LabeledField("Never take downloads from these sites") { HostListBox($manager.settings.neverCaptureFrom) }
    }

    private struct BrowserState: Identifiable {
        let browser: BrowserKind
        let status: BrowserConnections.Status
        var id: BrowserKind { browser }
    }

    private func title(_ state: BrowserState) -> String {
        switch state.status {
        case .connected: state.browser == tested ? "Connected, test arrived" : "Connected"
        case .turnedOff: "Turned off in browser"
        case .notSetUp: "Not set up"
        case .notInstalled: "Not installed"
        case .notAvailable: "Not available"
        }
    }

    private func tint(_ status: BrowserConnections.Status) -> Color {
        switch status {
        case .connected: Theme.accent
        case .turnedOff: Theme.warning
        case .notSetUp, .notInstalled, .notAvailable: Theme.secondaryText
        }
    }

    @ViewBuilder private func action(_ state: BrowserState) -> some View {
        let browser = state.browser
        Group {
            switch state.status {
            case .connected:
                Button(testing == browser ? "Testing…" : "Test") { test(browser) }.disabled(testing != nil)
            case .turnedOff: Button("Fix…") { model.open(.connect(browser)) }
            case .notSetUp: Button("Set up…") { model.open(.connect(browser)) }
            case .notInstalled: Text("")
            case .notAvailable: Button("Why?") { model.open(.connect(browser)) }
            }
        }
        .accessibilityHint(browser.rawValue)
    }

    /// When the test does not arrive, the set-up window shows what is missing.
    private func test(_ browser: BrowserKind) {
        testing = browser
        tested = nil
        Task {
            let arrived = await model.browsers.sendTestDownload(from: browser)
            testing = nil
            if arrived { tested = browser } else { model.open(.connect(browser)) }
        }
    }
}
