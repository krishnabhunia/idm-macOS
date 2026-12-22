import DownloadCore
import SwiftUI

/// A queue has finished, but some files failed.
struct QueueReportView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.closePrompt) private var closePrompt
    let report: QueueReport

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Table(report.rows) {
                TableColumn("File") { row in Text(row.fileName).lineLimit(1).truncationMode(.middle).help(row.fileName) }
                TableColumn("What happened") { row in Text(result(row)).help(result(row)) }
            }
            .tableStyle(.bordered)
            .frame(height: min(360, max(130, CGFloat(report.rows.count) * 26 + 36)))
            PromptFooter {
                Button("Close") { closePrompt() }.keyboardShortcut(.cancelAction)
                Button(report.failed.count == 1 ? "Retry 1 failed file" : "Retry \(report.failed.count) failed files") {
                    model.manager.retryFailed(report)
                    closePrompt()
                }
                .mainAction()
            }
        }
        .padding(16)
        .frame(width: 640)
    }

    private func result(_ row: QueueReport.Row) -> String {
        guard let failure = row.failure else { return "Downloaded" }
        let reason = Format.failure(failure)
        return reason.prefix(1).uppercased() + reason.dropFirst() + (row.tries > 1 ? ", tried \(row.tries) times" : "")
    }
}

/// The last chance to stop the Mac from sleeping or shutting down.
struct CountdownView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.closePrompt) private var closePrompt

    var body: some View {
        let countdown = model.manager.countdown
        let words = Self.words(countdown?.action ?? .nothing)
        AlertLayout(title: "All downloads finished", width: 330) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\(countdown?.secondsLeft ?? 0) s")
                    .font(.system(size: 44, weight: .bold)).monospacedDigit().foregroundStyle(Theme.accent)
                Text(words.what)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.updatesFrequently)
            ForEach(countdown?.reports ?? []) { Hint(Self.summary($0)) }
        } footer: {
            PromptFooter {
                Button(words.now) {
                    model.manager.performFinishActionNow()
                    closePrompt()
                }
                Button(words.stop) {
                    model.manager.cancelFinishAction()
                    closePrompt()
                }
                .mainAction()
            }
        }
        .onChange(of: countdown == nil) { if model.manager.countdown == nil { closePrompt() } }
    }

    private static func words(_ action: FinishAction) -> (what: String, now: String, stop: String) {
        switch action {
        case .sleep: ("until the Mac goes to sleep", "Sleep now", "Stay awake")
        case .shutDown: ("until the Mac shuts down", "Shut down now", "Keep it on")
        case .quit, .nothing: ("until this app quits", "Quit now", "Keep it open")
        }
    }

    /// "Night queue: 1 file downloaded, none failed."
    private static func summary(_ report: QueueReport) -> String {
        let failed = report.failed.count
        let done = report.rows.count - failed
        return "\(report.queueName): \(done == 1 ? "1 file" : "\(done) files") downloaded, \(failed == 0 ? "none" : "\(failed)") failed."
    }
}
