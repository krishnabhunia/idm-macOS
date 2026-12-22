import DownloadCore
import Foundation
import Observation

/// The state of each browser, shown in Settings > Browsers and in the "Connect a browser" windows.
@MainActor
@Observable
final class BrowserConnections {
    enum Status: Hashable {
        case connected
        /// The extension connected before, but not since this browser was last started.
        case turnedOff
        case notSetUp
        /// The browser is not on this Mac.
        case notInstalled
        /// Safari.
        case notAvailable
    }
    struct Checks: Hashable {
        var installed = false
        var allowedOnAllSites = false
        var connected = false
    }

    func status(of browser: BrowserKind) -> Status { todo() }
    /// The three ticks on board B14.
    func checks(for browser: BrowserKind) -> Checks { todo() }
    /// Writes the browser's helper file, so its extension can reach the app. Called when a "Connect" window opens.
    func prepare(_ browser: BrowserKind) throws { todo() }
    /// chrome://extensions and the like.
    func openExtensionsPage(of browser: BrowserKind) { todo() }
    /// Shows the unpacked extension folder in Finder.
    func revealExtensionFolder(for browser: BrowserKind) { todo() }
    /// Opens the Mozilla-signed file in Firefox. False when this build has none: it must be signed first.
    func installInFirefox() -> Bool { todo() }
    var hasSignedFirefoxExtension: Bool { todo() }
    /// Asks the extension to start a small download through the app. True when it arrived.
    func sendTestDownload(from browser: BrowserKind) async -> Bool { todo() }
    /// True when the app is no longer where the helper files say it is (board B14, "The app was moved").
    var needsRepair: Bool { todo() }
    func repair() throws { todo() }
    /// Starts listening for the browser helper. Called once at launch.
    func start(manager: DownloadManager, onLinks: @escaping (LinkList) -> Void) throws { todo() }
    func stop() { todo() }
    /// "Let the browser download it".
    func returnToBrowser(_ url: URL, browser: String) { todo() }
}

func todo(_ name: String = #function) -> Never { fatalError("Not written yet: \(name)") }
