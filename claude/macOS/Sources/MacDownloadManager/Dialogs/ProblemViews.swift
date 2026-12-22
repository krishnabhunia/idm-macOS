import AppKit
import DownloadCore
import SwiftUI

/// Board B6, "This URL has expired". Also opened by "Refresh URL…" for any unfinished download.
struct URLExpiredView: View {
    let id: UUID
    @Environment(AppModel.self) private var model
    @Environment(\.closePrompt) private var closePrompt
    @State private var newURL = ""
    @State private var isChecking = false
    @State private var problem: String?

    var body: some View {
        WhileExists(model.manager.item(id)) { item in
            let page = DialogText.page(item.context)
            let place = DialogText.percent(item).map { "from \($0)" } ?? "where it stopped"
            AlertLayout(title: item.state == .urlExpired ? "This URL has expired" : "Refresh the URL", width: 427) {
                Text(DialogText.stopped(item), emphasising: item.fileName).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 4) {
                    step(1, "Open the page the file came from.")
                    step(2, "Click its download link again.")
                    step(3, "In a connected browser, the new URL is picked up here. "
                        + "If it is the same file, the download continues \(place).")
                }
                LabeledField("Or paste a new URL") {
                    TextField("", text: $newURL, prompt: Text(verbatim: "https://")).textFieldStyle(.roundedBorder)
                }
                .disabled(isChecking)
                if let problem { Text(problem).foregroundStyle(Theme.error).fixedSize(horizontal: false, vertical: true) }
            } footer: {
                PromptFooter {
                    if isChecking { ProgressView().controlSize(.small).accessibilityLabel("Checking the new URL") }
                } buttons: {
                    Button("Not now", action: closePrompt).keyboardShortcut(.cancelAction)
                    if newURL.isEmpty {
                        Button("Open the page") { if let page { NSWorkspace.shared.open(page) } }.mainAction()
                            .disabled(page == nil)
                    } else {
                        Button("Continue") { refresh() }.mainAction()
                            .disabled(isChecking || DialogText.webURL(newURL) == nil)
                    }
                }
            }
            // The browser delivered a new URL, or the download was continued in another window.
            .onChange(of: item.state.isActive) { _, isActive in if isActive { closePrompt() } }
        }
        // While this window is open, the browser's next download of the same file continues this one.
        .onAppear { model.manager.awaitsNewURL = id }
        .onDisappear { if model.manager.awaitsNewURL == id { model.manager.awaitsNewURL = nil } }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(number).").frame(width: 18, alignment: .trailing)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func refresh() {
        guard let url = DialogText.webURL(newURL) else { return }
        isChecking = true
        problem = nil
        Task {
            let outcome = await model.manager.refreshURL(id, with: url)
            isChecking = false
            switch outcome {
            case .continued:
                closePrompt()
            case .differentFile(let newSize):
                closePrompt()
                model.open(.differentFile(id, url: url, newSize: newSize))
            case .failed(let failure):
                problem = "The new URL doesn’t work: \(DialogText.reason(failure))."
            }
        }
    }
}

/// Board B6, "Can't resume this file". The right-click menu asks the same before it restarts a download.
struct CannotResumeView: View {
    enum Reason: Hashable {
        case fileChanged(newSize: Int64?)
        case askedByUser
    }

    let id: UUID
    let reason: Reason
    @Environment(AppModel.self) private var model
    @Environment(\.closePrompt) private var closePrompt

    var body: some View {
        WhileExists(model.manager.item(id)) { item in
            AlertLayout(title: title, width: 397) {
                Text(explanation(item), emphasising: item.fileName).fixedSize(horizontal: false, vertical: true)
                if !item.state.isFinished {
                    VStack(alignment: .leading, spacing: 5) {
                        FactRow("You have", have(item))
                        if case .fileChanged(let newSize?) = reason { FactRow("New size", Format.size(newSize)) }
                    }
                }
                if item.receivedBytes > 0 && !item.state.isFinished {
                    Text("Restarting deletes the \(Format.size(item.receivedBytes)) you have.")
                }
            } footer: {
                PromptFooter {
                    Button("Delete and restart") {
                        model.manager.restart(id)
                        closePrompt()
                    }
                    .destructiveAction()
                    Button(reason == .askedByUser ? "Keep it" : "Keep it paused", action: closePrompt).mainAction()
                }
            }
            .escapeCloses(closePrompt)
        }
    }

    private var title: String {
        reason == .askedByUser ? "Restart from the beginning?" : "Can’t resume this file"
    }

    private func explanation(_ item: DownloadItem) -> String {
        if reason != .askedByUser {
            return "The file on the server has changed since you paused \(item.fileName). "
                + "Joining the old and new parts would give you a damaged file."
        }
        return item.state.isFinished
            ? "This deletes \(item.fileName) and downloads it again."
            : "\(item.fileName) is downloaded again from zero."
    }

    private func have(_ item: DownloadItem) -> String {
        Format.size(item.receivedBytes) + (item.totalBytes.map { " of \(Format.size($0))" } ?? "")
    }
}

/// Board B13, "Download failed".
struct FailedView: View {
    let id: UUID
    @Environment(AppModel.self) private var model
    @Environment(\.closePrompt) private var closePrompt
    @State private var folderProblem: String?

    private var failed: (item: DownloadItem, failure: DownloadFailure)? {
        guard let item = model.manager.item(id), case .failed(let failure) = item.state else { return nil }
        return (item, failure)
    }

    var body: some View {
        WhileExists(failed) { failed in
            let item = failed.item
            AlertLayout(title: "Download failed", width: 460) {
                Text(DialogText.failure(failed.failure, fileName: item.fileName), emphasising: item.fileName)
                    .fixedSize(horizontal: false, vertical: true)
                if item.canResume != false && !isFinal(failed.failure) { Hint("Nothing you already downloaded is lost.") }
                if let folderProblem {
                    Text(folderProblem).foregroundStyle(Theme.error).fixedSize(horizontal: false, vertical: true)
                }
            } footer: {
                PromptFooter {
                    if isFinal(failed.failure) {
                        Button("Close", action: closePrompt).mainAction()
                    } else {
                        Button("Not now", action: closePrompt)
                        if isAboutTheDisk(failed.failure) {
                            Button("Choose another folder…") { chooseFolder(item) }
                        }
                        Button("Try again") { tryAgain() }.mainAction()
                    }
                }
            }
            .escapeCloses(closePrompt)
        }
    }

    /// Trying again cannot help.
    private func isFinal(_ failure: DownloadFailure) -> Bool {
        switch failure {
        case .protectedMedia, .unsupportedMedia: true
        default: false
        }
    }

    private func isAboutTheDisk(_ failure: DownloadFailure) -> Bool {
        switch failure {
        case .diskFull, .cannotWrite: true
        default: false
        }
    }

    private func chooseFolder(_ item: DownloadItem) {
        guard let folder = DownloadFolderPanel.choose(from: item.folder) else { return }
        do {
            try model.manager.changeFolder(id, to: folder)
            tryAgain()
        } catch {
            folderProblem = "The download can’t be moved there: \(error.localizedDescription)"
        }
    }

    private func tryAgain() {
        closePrompt()
        model.manager.resume([id])
    }
}

/// Board B13, "This URL gives a different file".
struct DifferentFileView: View {
    let id: UUID
    let url: URL
    let newSize: Int64?
    @Environment(AppModel.self) private var model
    @Environment(\.closePrompt) private var closePrompt

    var body: some View {
        WhileExists(model.manager.item(id)) { item in
            AlertLayout(title: "This URL gives a different file", width: 447) {
                Text(DialogText.differentFile(newSize: newSize, oldSize: item.totalBytes)).fixedSize(horizontal: false, vertical: true)
            } footer: {
                PromptFooter {
                    Button(item.receivedBytes > 0 ? "Delete \(Format.size(item.receivedBytes)) and restart" : "Restart") {
                        model.manager.restart(id, with: url)
                        closePrompt()
                    }
                    .destructiveAction()
                    Button("Keep the old part", action: closePrompt).mainAction()
                }
            }
            .escapeCloses(closePrompt)
        }
    }
}
