import Foundation

/// Names shared by the app, the browser helper and the set-up code.
public enum AppIdentity {
    public static let displayName = "Mac Internet Files Download Manager"
    public static let version = "1.0.0"
    public static let bundleIdentifier = "io.github.krishnabhunia.mac-internet-files-download-manager"
    /// Browsers allow only lowercase letters, digits, dots and underscores here.
    public static let nativeHostName = "io.github.krishnabhunia.mac_internet_files_download_manager"
    public static let firefoxExtensionID = "mac-internet-files-download-manager@krishnabhunia.github.io"

    /// `~/Library/Application Support/<display name>` on macOS. Tests pass their own folder instead.
    public static var supportFolder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        return base.appendingPathComponent(displayName, isDirectory: true)
    }

    /// The socket the browser helper uses to reach the running app. Kept short: socket paths are limited to 104 bytes.
    public static var bridgeSocketURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/.mifdm.sock")
    }
}
