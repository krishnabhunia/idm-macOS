import DownloadCore
import SwiftUI

struct ConnectBrowserView: View {
    let browser: BrowserKind

    var body: some View {
        if browser == .safari { SafariView() } else { ConnectSteps(browser: browser) }
    }
}

private struct ConnectSteps: View {
    @Environment(AppModel.self) private var model
    @Environment(\.closePrompt) private var closePrompt
    let browser: BrowserKind
    @State private var problem: String?
    @State private var isTesting = false
    @State private var testArrived = false

    private var browsers: BrowserConnections { model.browsers }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Hint(note)
            if browser == .firefox { firefoxSteps } else { chromeSteps }
            // The ticks change in the browser, outside this app, so they are read again every second.
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let checks = browsers.checks(for: browser)
                CardBox(title: "Check") {
                    check("Extension installed", checks.installed)
                    check("Allowed on all sites", checks.allowedOnAllSites)
                    check("Connected to this app", checks.connected)
                }
            }
            if testArrived { Text("The test download arrived. \(browser.rawValue) is ready.").foregroundStyle(Theme.accent) }
            if let problem { ProblemText(problem) }
            PromptFooter {
                Button(testArrived ? "Done" : "Later") { closePrompt() }.keyboardShortcut(.cancelAction)
                Button(isTesting ? "Testing…" : "Send a test download", action: test).mainAction().disabled(isTesting)
            }
        }
        .padding(16)
        .frame(width: 474)
        .onAppear(perform: prepare)
    }

    private var note: String {
        switch browser {
        case .edge: "Chrome and Brave use the same steps."
        case .brave: "Chrome and Edge use the same steps."
        case .firefox: "Firefox only keeps extensions that Mozilla has signed."
        default: "Edge and Brave use the same steps."
        }
    }

    @ViewBuilder private var chromeSteps: some View {
        step(1, "Open \(browser.rawValue)’s extensions page.") {
            Button("Open page") { browsers.openExtensionsPage(of: browser) }
        }
        step(2, "Turn on Developer mode, and leave it on.") { EmptyView() }
        step(3, "Click Load unpacked and choose this folder.") {
            Button("Show folder") { browsers.revealExtensionFolder(for: browser) }
        }
    }

    @ViewBuilder private var firefoxSteps: some View {
        step(1, "Install the signed extension file.") {
            Button("Install in Firefox") {
                if !browsers.installInFirefox() { problem = "Firefox didn’t open the extension file." }
            }
            .disabled(!browsers.hasSignedFirefoxExtension)
        }
        if !browsers.hasSignedFirefoxExtension {
            WarningBox("This copy of the app has no extension file signed by Mozilla, so Firefox can’t be connected yet.")
        }
        step(2, "Allow it on all sites when Firefox asks.") { EmptyView() }
        step(3, "Come back here and test.") { EmptyView() }
    }

    private func step<Action: View>(_ number: Int, _ text: String, @ViewBuilder action: () -> Action) -> some View {
        HStack(spacing: 8) {
            Text("\(number).").monospacedDigit().frame(width: 16, alignment: .trailing)
            Text(text)
            Spacer(minLength: 8)
            action()
        }
        .frame(minHeight: 26)
    }

    private func check(_ title: String, _ isDone: Bool) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: isDone ? "checkmark" : "clock").foregroundStyle(isDone ? Theme.accent : Theme.warning)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(isDone ? "Done" : "Not yet")
    }

    private func prepare() {
        do {
            try browsers.prepare(browser)
        } catch {
            problem = "\(browser.rawValue) couldn’t be prepared: \(error.localizedDescription)"
        }
    }

    private func test() {
        isTesting = true
        testArrived = false
        problem = nil
        Task {
            testArrived = await browsers.sendTestDownload(from: browser)
            isTesting = false
            if !testArrived { problem = "No test download arrived from \(browser.rawValue). Check the steps above." }
        }
    }
}

private struct SafariView: View {
    @Environment(\.closePrompt) private var closePrompt

    var body: some View {
        AlertLayout(title: "Why Safari isn’t available", width: 432) {
            Text("Safari only keeps extensions signed with a paid Apple Developer account. You can still use this app with Safari:")
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 3) {
                bullet("Copy a link and choose Add URL.")
                bullet("Drag a link into the main window.")
                bullet("Turn on “Watch the clipboard” in General settings.")
            }
        } footer: {
            PromptFooter { Button("OK") { closePrompt() }.mainAction() }
        }
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("•").accessibilityHidden(true)
            Text(text)
        }
        .padding(.leading, 6)
    }
}

/// The browsers' helper files still name the place the app was in before.
struct AppMovedView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.closePrompt) private var closePrompt
    @State private var problem: String?

    var body: some View {
        AlertLayout(title: "The app was moved", width: 432) {
            Text("Your browsers still look for it in its old place, so they can’t connect.")
                .fixedSize(horizontal: false, vertical: true)
            if let problem { ProblemText(problem) }
        } footer: {
            PromptFooter {
                Button("Not now") { closePrompt() }.keyboardShortcut(.cancelAction)
                Button("Repair connections", action: repair).mainAction()
            }
        }
    }

    private func repair() {
        do {
            try model.browsers.repair()
            closePrompt()
        } catch {
            problem = "The connections couldn’t be repaired: \(error.localizedDescription)"
        }
    }
}
