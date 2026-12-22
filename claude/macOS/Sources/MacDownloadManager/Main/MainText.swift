import DownloadCore
import Foundation

/// Sentences in the status bar and in the queue menus (boards B1, B3 and B12).
enum MainText {
    static func counts(active: Int, waiting: Int, failed: Int) -> String {
        let parts = [(active, "active"), (waiting, "waiting"), (failed, "failed")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
        return parts.isEmpty ? "No active downloads" : parts.joined(separator: ", ")
    }

    static func speedLimit(_ status: DownloadManager.LimitStatus) -> String {
        switch status {
        case .off: return "off"
        case .startsAt(let time): return "starts at \(time.text)"
        case .on(let total, let each, let until):
            let limits = [total.map { Format.speed(Double($0)) }, each.map { Format.speed(Double($0)) + " each" }]
                .compactMap(\.self)
            if limits.isEmpty { return "no limit set" }
            return limits.joined(separator: ", ") + (until.map { " until \($0.text)" } ?? "")
        }
    }

    /// "leave the Mac on". Menus start it with a capital.
    static func finishAction(_ action: FinishAction) -> String {
        switch action {
        case .nothing: "leave the Mac on"
        case .quit: "quit this app"
        case .sleep: "put the Mac to sleep"
        case .shutDown: "shut down the Mac"
        }
    }

    static func files(_ count: Int) -> String { count == 1 ? "1 file" : "\(count) files" }

    /// Grey text at the end of a line in the "Start queue" menu.
    static func startDetail(_ queue: DownloadQueue, files count: Int) -> String {
        if queue.isRunning { return "Running" }
        return queue.schedule.startsAt.map { "Starts \($0.text)" } ?? files(count)
    }

    static func stopDetail(_ queue: DownloadQueue, files count: Int) -> String {
        queue.isRunning ? files(count) : "Not running"
    }

    /// "Next: Night queue at 01:00", with the day when it is not within 24 hours.
    static func nextRun(_ queueName: String, at date: Date, now: Date, calendar: Calendar) -> String {
        let time = clock(date, calendar)
        if date.timeIntervalSince(now) < 86400 { return "Next: \(queueName) at \(time)" }
        return "Next: \(queueName) on \(weekday(date, calendar)) at \(time)"
    }

    /// "Wait until 01:00 tonight"
    static func wait(until date: Date?, now: Date, calendar: Calendar) -> String {
        guard let date else { return "Skip this run" }
        let time = clock(date, calendar)
        if date.timeIntervalSince(now) >= 86400 { return "Wait until \(time) on \(weekday(date, calendar))" }
        let hour = calendar.component(.hour, from: date)
        if hour >= 18 || hour < 6 { return "Wait until \(time) tonight" }
        return "Wait until \(time) " + (calendar.isDate(date, inSameDayAs: now) ? "today" : "tomorrow")
    }

    private static func clock(_ date: Date, _ calendar: Calendar) -> String {
        ClockTime(calendar.component(.hour, from: date), calendar.component(.minute, from: date)).text
    }

    private static func weekday(_ date: Date, _ calendar: Calendar) -> String {
        calendar.weekdaySymbols[calendar.component(.weekday, from: date) - 1]
    }
}

extension String {
    /// "quit this app" becomes "Quit this app".
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
