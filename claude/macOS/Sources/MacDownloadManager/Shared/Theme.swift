import DownloadCore
import SwiftUI

/// Colours and sizes from the approved boards. Everything else follows the system.
enum Theme {
    static let accent = Color(light: 0x0B6B5D, dark: 0x6ED3C0)
    /// Filled buttons and the selected sidebar row: white text stays readable on it in both modes.
    static let accentFill = Color(light: 0x0B6B5D, dark: 0x0F7463)
    static let track = Color(light: 0xCFE3DF, dark: 0x33423E)
    static let selection = Color(light: 0xD5E9E5, dark: 0x1F4F47)
    static let error = Color(light: 0xA3211A, dark: 0xFFB4A6)
    static let warning = Color(light: 0xA05A00, dark: 0xF0B96A)
    static let warningBackground = Color(light: 0xFBF1DD, dark: 0x3A2E18)
    static let secondaryText = Color(light: 0x525C59, dark: 0xA9B6B2)
    /// Behind the title and the tabs of a window that has tabs.
    static let titleBar = Color(light: 0xE6EBEA, dark: 0x27302E)

    // Toolbar icons
    static let go = Color(light: 0x0B6B5D, dark: 0x6ED3C0)
    static let halt = Color(light: 0xA05A00, dark: 0xF0B96A)
    static let remove = Color(light: 0xB3261E, dark: 0xFF9D92)
    static let tool = Color(light: 0x1F5FA8, dark: 0x8FC1F7)
}

extension Color {
    init(light: UInt32, dark: UInt32) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255,
                           blue: Double(hex & 0xFF) / 255, alpha: 1)
        })
    }
}

/// Text shown for sizes, speeds, times and states, the same everywhere.
enum Format {
    /// "6.2 GB", "about 1.9 GB", "Unknown"
    static func size(_ bytes: Int64?, isEstimate: Bool = false) -> String {
        guard let bytes else { return "Unknown" }
        return (isEstimate ? "about " : "") + bytes.formatted(.byteCount(style: .file, spellsOutZero: false))
    }

    /// "11.8 MB/s"
    static func speed(_ bytesPerSecond: Double) -> String {
        let bytes = bytesPerSecond.isFinite ? Int64(max(0, bytesPerSecond)) : 0
        return (bytes == 0 ? "0 MB" : bytes.formatted(.byteCount(style: .file))) + "/s"
    }

    /// "3 min 9 s", "2 h 5 min"
    static func time(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite else { return "" }
        let total = Int(seconds.rounded(.up))
        if total < 60 { return "\(total) s" }
        if total < 3600 { return "\(total / 60) min \(total % 60) s" }
        if total < 86400 { return "\(total / 3600) h \(total % 3600 / 60) min" }
        return "\(total / 86400) d \(total % 86400 / 3600) h"
    }

    /// "Today 18:02", "Yesterday 23:15", "12 Dec 2026 09:30"
    static func date(_ date: Date?) -> String {
        guard let date else { return "" }
        let calendar = Calendar.current
        let time = clock(date, calendar)
        if calendar.isDateInToday(date) { return "Today \(time)" }
        if calendar.isDateInYesterday(date) { return "Yesterday \(time)" }
        return date.formatted(.dateTime.day().month(.abbreviated).year()) + " " + time
    }

    /// "18:02", on every Mac: the times of the queues are written the same way.
    static func clock(_ date: Date, _ calendar: Calendar) -> String {
        ClockTime(calendar.component(.hour, from: date), calendar.component(.minute, from: date)).text
    }

    /// "~/Downloads/Compressed"
    static func path(_ url: URL) -> String { (url.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath }

    /// One line for the failure: "login refused", "not enough disk space".
    static func failure(_ failure: DownloadFailure) -> String {
        switch failure {
        case .loginRefused: "login refused"
        case .notFound: "file not found on the server"
        case .forbidden: "the server refused access"
        case .serverError(let status): "server error \(status)"
        case .unexpectedReply(let text), .other(let text): text
        case .diskFull: "not enough disk space"
        case .cannotWrite(let text): "can't save the file: \(text)"
        case .noConnection: "no connection to the server"
        case .timedOut: "the server took too long to answer"
        case .hostNotFound: "server not found"
        case .fileChanged: "the file on the server has changed"
        case .insecureConnection(let text): "connection not secure: \(text)"
        case .unsupportedMedia: "format not supported"
        case .protectedMedia: "protected video"
        case .joiningFailed(let text): "couldn't join video and audio: \(text)"
        }
    }
}
