import AppKit
import DownloadCore
import SwiftUI

/// Every change is saved at once, so there is no Save button.
struct SettingsView: View {
    @Environment(\.setPromptTitle) private var setPromptTitle
    let initialTab: SettingsTab
    @State private var tab: SettingsTab

    init(initialTab: SettingsTab) {
        self.initialTab = initialTab
        self.tab = initialTab
    }

    var body: some View {
        VStack(spacing: 0) {
            PaneTabs(items: SettingsTab.allCases.map { .init(tab: $0, title: $0.rawValue, symbol: $0.symbol) }, selection: $tab)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
            Divider()
            VStack(alignment: .leading, spacing: 13) {
                switch tab {
                case .general: GeneralSettings()
                case .browsers: BrowserSettings()
                case .categories: CategorySettings()
                case .connection: ConnectionSettings()
                case .proxy: ProxySettingsTab()
                case .siteLogins: LoginSettings()
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.checkbox)
        .frame(width: 552)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: tab, initial: true) { setPromptTitle(tab.rawValue) }
        .onChange(of: initialTab) { tab = initialTab }
    }
}

private extension SettingsTab {
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .browsers: "globe"
        case .categories: "folder"
        case .connection: "arrow.down.circle"
        case .proxy: "network"
        case .siteLogins: "key"
        }
    }
}

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    /// What macOS says, not what was last chosen here: the user can also change it in System Settings.
    @State private var opensAtLogin = LoginItem.isEnabled
    @State private var loginProblem: String?

    var body: some View {
        @Bindable var manager = model.manager
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Open the app when I log in", isOn: $opensAtLogin)
            if let loginProblem { ProblemText(loginProblem).padding(.leading, 20) }
            Toggle("Keep downloading when I close the window", isOn: $manager.settings.keepsRunningWithoutWindow)
            Toggle("Watch the clipboard for download URLs", isOn: $manager.settings.watchesClipboard)
        }
        .onChange(of: opensAtLogin) { applyLoginItem() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            opensAtLogin = LoginItem.isEnabled
            if opensAtLogin { loginProblem = nil }
        }
        CardBox(title: "Windows") {
            Toggle("Show “Download file info” before each download", isOn: $manager.settings.showsFileInfo)
            Toggle("Start fetching while that window is open", isOn: $manager.settings.fetchesWhileFileInfoIsOpen)
                .disabled(!manager.settings.showsFileInfo)
            Toggle("Show the status window for each download", isOn: $manager.settings.showsStatusWindow)
            Toggle("Show the finished window", isOn: $manager.settings.showsFinishedWindow)
        }
        CardBox(title: "Notifications") {
            Toggle("When a download finishes", isOn: $manager.settings.notifiesWhenFinished)
            Toggle("When a download fails or its URL expires", isOn: $manager.settings.notifiesWhenFailed)
            Toggle("Play a sound", isOn: $manager.settings.playsSound)
        }
    }

    private func applyLoginItem() {
        let wanted = opensAtLogin
        guard wanted != LoginItem.isEnabled else { return }
        loginProblem = nil
        do {
            try LoginItem.set(wanted)
            if LoginItem.isEnabled != wanted {
                loginProblem = "macOS has not allowed this yet. Turn it on in System Settings, General, Login Items."
            }
        } catch {
            loginProblem = "macOS didn’t change this: \(error.localizedDescription)"
        }
        opensAtLogin = LoginItem.isEnabled
        model.manager.settings.opensAtLogin = wanted
    }
}
