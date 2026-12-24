import DownloadCore
import SwiftUI

/// Picks the view for a prompt. Each view reads `AppModel` from the environment and closes itself with `\.closePrompt`.
struct PromptView: View {
    let prompt: Prompt

    var body: some View {
        switch prompt {
        case .addURL: AddURLView()
        case .fileInfo(let id): FileInfoView(pendingID: id)
        case .duplicate(let id): DuplicateView(pendingID: id)
        case .pendingLogin(let id): LoginView(target: .pending(id))
        case .status(let id): StatusView(id: id)
        case .finished(let id): FinishedView(id: id)
        case .urlExpired(let id): URLExpiredView(id: id)
        case .cannotResume(let id, let newSize): CannotResumeView(id: id, reason: .fileChanged(newSize: newSize))
        case .confirmRestart(let id): CannotResumeView(id: id, reason: .askedByUser)
        case .failed(let id): FailedView(id: id)
        case .login(let id): LoginView(target: .download(id))
        case .confirmPause(let ids): ConfirmPauseView(ids: ids, quits: false)
        case .confirmPauseAndQuit: ConfirmPauseView(ids: [], quits: true)
        case .confirmRemove(let ids): ConfirmRemoveView(ids: ids)
        case .differentFile(let id, let url, let newSize): DifferentFileView(id: id, url: url, newSize: newSize)
        case .getInfo(let id): GetInfoView(id: id)
        case .scheduler: SchedulerView()
        case .editQueue(let id): QueueEditorView(id: id)
        case .queueReport(let report): QueueReportView(report: report)
        case .countdown: CountdownView()
        case .numberedURLs: NumberedURLsView()
        case .linkList(let source): LinkListView(source: source)
        case .speedLimit: SpeedLimitView()
        case .mediaFound: MediaFoundView()
        case .settings(let tab): SettingsView(initialTab: tab)
        case .editCategory(let id): CategoryEditorView(id: id)
        case .editLogin(let id): LoginEditorView(id: id)
        case .editServerRule(let id): ServerRuleEditorView(id: id)
        case .connect(let browser): ConnectBrowserView(browser: browser)
        case .appMoved: AppMovedView()
        }
    }
}

extension Prompt {
    var style: PromptStyle {
        switch self {
        case .status, .scheduler, .mediaFound: .window
        case .addURL, .fileInfo, .finished, .getInfo, .queueReport, .numberedURLs, .linkList, .speedLimit, .settings: .dialog
        case .connect(let browser): browser == .safari ? .alert : .dialog
        default: .alert
        }
    }

    /// The title bar has the colour of the tabs, so that both are one area.
    var hasTabs: Bool {
        switch self {
        case .status, .scheduler, .settings: true
        default: false
        }
    }

    /// Title-bar text. Alerts show their title inside the window instead.
    @MainActor func title(_ model: AppModel) -> String {
        switch self {
        case .addURL: "Add URL"
        case .fileInfo: "Download file info"
        case .status(let id): model.statusTitle(id)
        case .finished: "Download finished"
        case .getInfo(let id): model.manager.item(id)?.fileName ?? "Get Info"
        case .scheduler: "Scheduler"
        case .queueReport(let report): "\(report.queueName) finished with problems"
        case .numberedURLs: "Numbered URLs"
        case .linkList(.clipboard): "Links from the clipboard"
        // Links that were pasted or dropped have no page.
        case .linkList(.browser(let list)): list.page.map { "Links from \($0.host() ?? "the browser")" } ?? "Links"
        case .speedLimit: "Speed limit"
        case .mediaFound: "Media found"
        case .settings(let tab): tab.rawValue
        case .connect(let browser): "Connect \(browser.rawValue)"
        default: ""
        }
    }
}

extension EnvironmentValues {
    /// Closes the window the view is in.
    @Entry var closePrompt: @MainActor () -> Void = {}
    /// Changes the title of the window the view is in (settings tabs).
    @Entry var setPromptTitle: @MainActor (String) -> Void = { _ in }
}
