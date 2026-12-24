import DownloadCore
import Foundation

enum BrowserKind: String, CaseIterable, Identifiable, Codable, Hashable {
    case chrome = "Chrome", edge = "Edge", brave = "Brave", firefox = "Firefox", safari = "Safari"
    var id: String { rawValue }
}

/// Every window apart from the main window. `WindowManager` shows each one once: asking again brings it to the front.
/// The comment names the approved board.
enum Prompt: Hashable {
    // Adding
    case addURL                                         // B4
    case fileInfo(pending: UUID)                        // B4, B16 (with the "can't resume" warning when needed)
    case duplicate(pending: UUID)                       // B4
    case pendingLogin(pending: UUID)                    // B13, login needed before the download exists
    // One download
    case status(UUID)                                   // B5, B16
    case finished(UUID)                                 // B6
    case urlExpired(UUID)                               // B6
    case cannotResume(UUID, newSize: Int64?)            // B6
    case confirmRestart(UUID)                           // B6 wording, from the right-click menu
    case failed(UUID)                                   // B13
    case login(UUID)                                    // B13
    case confirmPause(Set<UUID>)                        // B13, "Pausing loses 1.2 GB"
    case confirmPauseAndQuit                            // B13 wording, when quitting would lose data
    case confirmRemove(Set<UUID>)                       // B13, both variants
    case differentFile(UUID, url: URL, newSize: Int64?) // B13
    case getInfo(UUID)                                  // B15
    // Queues and batch
    case scheduler                                      // B7
    case editQueue(UUID?)                               // B15, nil makes a new queue; also used to rename
    case queueReport(QueueReport)                       // B13
    case countdown                                      // B6
    case numberedURLs                                   // B8
    case linkList(LinkListSource)                       // B8
    // Tools
    case speedLimit                                     // B10
    case mediaFound                                     // B10
    // Settings and set-up
    case settings(SettingsTab)                          // B11, B16
    case editCategory(UUID?)                            // B15
    case editLogin(UUID?)                               // B15
    case editServerRule(UUID?)                          // B15
    case connect(BrowserKind)                           // B14, `.safari` shows "Why Safari isn't available"
    case appMoved                                       // B14

    /// Windows of the same kind share one window: a new settings tab does not open a second Settings window.
    var windowKey: String {
        switch self {
        case .settings: "settings"
        case .fileInfo(let id), .duplicate(let id), .pendingLogin(let id): "pending-\(id)"
        default: "\(self)"
        }
    }
}

enum LinkListSource: Hashable {
    case clipboard
    case browser(LinkList)
}

enum SettingsTab: String, CaseIterable, Identifiable, Hashable {
    case general = "General", browsers = "Browsers", categories = "Categories"
    case connection = "Connection", proxy = "Proxy", siteLogins = "Site logins"
    var id: String { rawValue }
}

/// How a prompt's window looks. Follows the boards: questions have no window buttons.
enum PromptStyle {
    /// Close, minimise and zoom.
    case window
    /// Close only.
    case dialog
    /// No title bar and no window buttons; Escape chooses the safe answer.
    case alert
}
