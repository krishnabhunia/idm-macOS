import DownloadCore

/// macOS notifications and the finished sound.
@MainActor
final class Notifier {
    static let shared = Notifier()
    func finished(_ item: DownloadItem) { todo() }
    func failed(_ item: DownloadItem) { todo() }
    func urlExpired(_ item: DownloadItem) { todo() }
    func playSound() { todo() }
}
