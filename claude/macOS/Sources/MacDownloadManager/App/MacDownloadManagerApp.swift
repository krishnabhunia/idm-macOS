import AppKit

/// AppKit runs the app, and SwiftUI draws what is in its windows. The boards ask for windows that SwiftUI scenes
/// can't give: questions without window buttons, one window for each download, and a toolbar under the title.
@main
@MainActor
enum MacDownloadManagerApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        // `NSApplication` does not keep its delegate.
        withExtendedLifetime(delegate) { app.run() }
    }
}
