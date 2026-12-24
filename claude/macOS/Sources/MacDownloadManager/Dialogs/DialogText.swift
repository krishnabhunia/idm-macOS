import DownloadCore
import Foundation

/// The sentences and small rules behind the adding and single-download windows, kept apart from the views so tests can read them.
enum DialogText {
    // MARK: What the user typed

    /// An http or https address. A missing "https://" is added only when the user typed the text.
    static func webURL(_ text: String, addsScheme: Bool = true) -> URL? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        if !text.contains("://") {
            guard addsScheme, text.prefix(while: { $0 != "/" }).contains(".") else { return nil }
            text = "https://" + text
        }
        guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased()),
              let host = url.host(), !host.isEmpty else { return nil }
        return url
    }

    /// Splits "~/Downloads/Compressed/notes.zip". A name without a folder stays in `folder`. Nil when there is no file name.
    static func destination(_ text: String, in folder: URL) -> (folder: URL, name: String)? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = (text as NSString).expandingTildeInPath
        let name = (path as NSString).lastPathComponent
        guard !text.isEmpty, text != "~", !text.hasSuffix("/"), ![".", ".."].contains(name) else { return nil }
        if !path.contains("/") { return (folder, name) }
        guard path.hasPrefix("/") else { return nil }
        return (URL(fileURLWithPath: (path as NSString).deletingLastPathComponent, isDirectory: true), name)
    }

    /// "report.pdf", or "report (2).pdf" when the first is taken. The manager picks names the same way.
    static func freeName(_ name: String, isTaken: (String) -> Bool) -> String {
        guard isTaken(name) else { return name }
        var ending = (name as NSString).pathExtension
        var base = (name as NSString).deletingPathExtension
        if base.lowercased().hasSuffix(".tar") {
            ending = base.suffix(3) + "." + ending
            base.removeLast(4)
        }
        var number = 2
        while true {
            let candidate = "\(base) (\(number))" + (ending.isEmpty ? "" : ".\(ending)")
            if !isTaken(candidate) { return candidate }
            number += 1
        }
    }

    // MARK: Download file info

    static func summary(_ pending: PendingDownload) -> (title: String, detail: String) {
        if let problem = pending.problem { return ("Can’t check this file", capitalised(reason(problem)) + ".") }
        if pending.isChecking && pending.totalBytes == nil {
            return ("Checking…", "Asking \(pending.url.host() ?? "the server") about this file.")
        }
        var detail: [String] = []
        switch pending.canResume {
        case true?: detail.append("Can be paused and resumed.")
        // The amber box says the rest.
        case false?: detail.append((pending.url.host() ?? "") + (pending.fetchedBytes > 0 ? "." : ""))
        case nil where !pending.isChecking: detail.append("The server doesn’t say if it can be paused and resumed.")
        default: break
        }
        if pending.fetchedBytes > 0 { detail.append("Already fetched \(Format.size(pending.fetchedBytes)) while you decide.") }
        let size = pending.totalBytes == nil ? "Size unknown" : Format.size(pending.totalBytes, isEstimate: pending.sizeIsEstimate)
        guard pending.canResume == false else { return (size, detail.joined(separator: " ")) }
        return ("\(pending.fileName), \(pending.totalBytes == nil ? "size unknown" : size)", detail.joined(separator: " "))
    }

    /// The folder of a file that is replaced says nothing about where the rest of its category should go.
    static func remembersFolder(_ pending: PendingDownload, of category: DownloadCategory?) -> Bool {
        category == nil || category?.folder == pending.folder
    }

    /// "Night queue, starts 01:00", or "Main queue, running now", where a file does not wait.
    static func queueChoice(_ queue: DownloadQueue) -> String {
        if queue.isRunning { return "\(queue.name), running now" }
        return queue.schedule.startsAt.map { "\(queue.name), starts \($0.text)" } ?? queue.name
    }

    static func duplicate(_ item: DownloadItem, now: Date = Date(), calendar: Calendar = .current) -> String {
        let question = "What should happen with the new one?"
        guard item.state.isFinished else { return "\(item.fileName) is already in your list and isn’t finished. \(question)" }
        guard let date = item.dateFinished else { return "\(item.fileName) was downloaded before. \(question)" }
        let time = Format.clock(date, calendar)
        let day = if calendar.isDate(date, inSameDayAs: now) {
            "today"
        } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            "yesterday"
        } else {
            "on " + date.formatted(.dateTime.day().month(.abbreviated).year())
        }
        return "\(item.fileName) was downloaded \(day) at \(time). \(question)"
    }

    // MARK: Status

    /// "about 5 min". The length of a stream is only an estimate, so seconds would promise too much.
    static func roughTime(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite else { return "" }
        return "about " + (seconds < 3600 ? "\(max(1, Int((seconds / 60).rounded()))) min" : Format.time(seconds))
    }

    /// Says why no data is coming in. Nil while it downloads normally.
    static func note(_ item: DownloadItem) -> String? {
        switch item.state {
        case .downloading: item.canResume == false ? "1 connection, because the server allows no more." : nil
        case .notStarted: "Not started yet."
        case .waiting: "Waiting for its turn."
        case .connecting: "Connecting to the server."
        case .joining: "Everything is here. Joining the pieces."
        case .paused: "Paused."
        case .retrying(let attempt, let of, _, let failure):
            "\(capitalised(reason(failure))). Trying again, attempt \(attempt) of \(of)."
        case .urlExpired: "The server no longer accepts this URL."
        case .failed(let failure): "Failed: \(reason(failure))."
        case .finished: "Finished."
        }
    }

    static func connection(_ connection: ConnectionProgress) -> (downloaded: String, info: String) {
        let received = wholeMegabytes(connection.received)
        let info = switch connection.phase {
        case .connecting: "Connecting"
        case .receiving: "Receiving data"
        case .waiting: "Waiting"
        case .done: "Finished"
        }
        return (connection.length.map { "\(received) of \(wholeMegabytes($0))" } ?? received, info)
    }

    /// "399 MB". With decimals that come and go, the text would jump while it counts.
    private static func wholeMegabytes(_ bytes: Int64) -> String {
        Format.size((1_000_000..<1_000_000_000).contains(bytes) ? bytes / 1_000_000 * 1_000_000 : bytes)
    }

    // MARK: Results and problems

    static func percent(_ item: DownloadItem) -> String? { item.fraction.map { "\(Int($0 * 100))%" } }

    /// "dataset.tar.gz stopped at 47%. You have 1.5 GB of it."
    static func stopped(_ item: DownloadItem) -> String {
        let place = percent(item).map { " at \($0)" } ?? ""
        return "\(item.fileName) stopped\(place)." + (item.receivedBytes > 0 ? " You have \(Format.size(item.receivedBytes)) of it." : "")
    }

    static func failure(_ failure: DownloadFailure, fileName: String) -> String {
        switch failure {
        case .diskFull(let needed, let available):
            "\(fileName) needs \(Format.size(needed)), but the disk has only \(Format.size(available)) free."
        case .protectedMedia: "\(fileName) is protected by its provider and can’t be downloaded."
        case .unsupportedMedia: "\(fileName) is in a format that is not supported."
        default: "\(fileName) can’t be downloaded: \(reason(failure))."
        }
    }

    static func differentFile(newSize: Int64?, oldSize: Int64?) -> String {
        guard let newSize, let oldSize, newSize != oldSize else {
            return "The new file is not the one you started, so the two can’t be joined."
        }
        return "The new file is \(Format.size(newSize)). The one you started is \(Format.size(oldSize)), so the two can’t be joined."
    }

    /// `files` are the downloads whose servers cannot resume.
    static func losing(_ files: [DownloadItem], quits: Bool) -> String {
        let action = quits ? "quit" : "pause"
        if files.count == 1 {
            return "This server can’t resume \(files[0].fileName). If you \(action), the download starts again from zero."
        }
        return "The servers can’t resume \(files.count) of these downloads. If you \(action), they start again from zero."
    }

    static func remove(_ items: [DownloadItem]) -> (title: String, text: String) {
        let unfinished = items.filter { !$0.state.isFinished }
        let lost = unfinished.reduce(0) { $0 + $1.receivedBytes }
        if items.count == 1 {
            let item = items[0]
            if unfinished.isEmpty {
                return ("Remove \(item.fileName) from the list?",
                        "The file stays in \(Format.path(item.folder)) unless you move it to the Trash.")
            }
            return ("Remove \(item.fileName)?",
                    lost > 0 ? "This download isn’t finished. Removing it deletes the \(Format.size(lost)) you have."
                        : "This download isn’t finished. Nothing has been downloaded yet.")
        }
        if unfinished.isEmpty {
            return ("Remove \(items.count) downloads from the list?", "The files stay on this Mac unless you move them to the Trash.")
        }
        let count = unfinished.count == 1 ? "1 of them isn’t" : "\(unfinished.count) of them aren’t"
        let deleted = lost > 0 ? " Removing them deletes the \(Format.size(lost)) you have." : ""
        let kept = unfinished.count < items.count ? " Finished files stay on this Mac." : ""
        return ("Remove \(items.count) downloads?", "\(count) finished." + deleted + kept)
    }

    // MARK: Get Info

    static func status(_ item: DownloadItem) -> String {
        let place = percent(item).map { " at \($0)" } ?? ""
        return switch item.state {
        case .notStarted: "Not started"
        case .waiting: "Waiting"
        case .connecting: "Connecting"
        case .downloading: "Downloading" + (percent(item).map { ", \($0)" } ?? "")
        case .joining: "Joining the pieces"
        case .paused: "Paused" + place
        case .retrying(let attempt, let of, _, _): "Trying again, attempt \(attempt) of \(of)"
        case .urlExpired: "URL expired" + place
        case .failed(let failure): "Failed: \(reason(failure))"
        case .finished: "Finished"
        }
    }

    /// "3.2 GB, 1.5 GB downloaded"
    static func size(_ item: DownloadItem) -> String {
        let total = Format.size(item.totalBytes, isEstimate: item.sizeIsEstimate)
        return item.state.isFinished ? total : "\(total), \(Format.size(item.receivedBytes)) downloaded"
    }

    /// "data.example.org/releases"
    static func foundOn(_ context: RequestContext) -> String? {
        guard let page = page(context), let host = page.host() else { return nil }
        let path = page.path(percentEncoded: false)
        return host + (path.hasSuffix("/") ? String(path.dropLast()) : path)
    }

    /// The web page the file came from.
    static func page(_ context: RequestContext) -> URL? {
        context.sourcePage ?? context.referrer.flatMap { webURL($0, addsScheme: false) }
    }

    /// Some reasons come from macOS and end with a full stop, others don't.
    static func reason(_ failure: DownloadFailure) -> String {
        let text = Format.failure(failure)
        return text.hasSuffix(".") ? String(text.dropLast()) : text
    }

    private static func capitalised(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }
}
