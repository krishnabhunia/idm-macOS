import AppKit
import DownloadCore
import UserNotifications

/// macOS notifications and the finished sound.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    private enum Action {
        static let open = "open", showInFinder = "showInFinder"
        static let finishedCategory = "finished"
    }

    /// The user clicked a notification of this download.
    private var onClick: ((UUID) -> Void)?

    /// Call during launch, so that a click that opened the app arrives here.
    func start(onClick: @escaping (UUID) -> Void) {
        self.onClick = onClick
        guard Self.isAvailable else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([
            UNNotificationCategory(
                identifier: Action.finishedCategory,
                actions: [
                    UNNotificationAction(identifier: Action.open, title: "Open"),
                    UNNotificationAction(identifier: Action.showInFinder, title: "Show in Finder"),
                ],
                intentIdentifiers: []),
        ])
    }

    func finished(_ item: DownloadItem) {
        Self.post("Download finished", item, Format.size(item.totalBytes ?? item.receivedBytes), category: Action.finishedCategory)
    }

    func failed(_ item: DownloadItem) {
        guard case .failed(let failure) = item.state else { return }
        Self.post("Download failed", item, Format.failure(failure).capitalizedFirst)
    }

    func urlExpired(_ item: DownloadItem) {
        Self.post("This URL has expired", item, "Open the page it came from to continue.")
    }

    func cannotResume(_ item: DownloadItem) {
        Self.post("Can’t resume this file", item, "The file on the server has changed.")
    }

    func playSound() { NSSound(named: "Glass")?.play() }

    /// `UNUserNotificationCenter` stops the program when it runs outside an app, as in the tests.
    private nonisolated static var isAvailable: Bool { Bundle.main.bundleIdentifier == AppIdentity.bundleIdentifier }

    /// macOS asks for permission the first time only. Without it nothing is shown, and nothing else changes.
    private nonisolated static func post(_ title: String, _ item: DownloadItem, _ detail: String, category: String = "") {
        guard isAvailable else { return }
        let id = item.id.uuidString, fileName = item.fileName, path = item.fileURL.path(percentEncoded: false)
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { @Sendable isAllowed, _ in
            guard isAllowed else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.subtitle = fileName
            content.body = detail
            content.categoryIdentifier = category
            content.userInfo = ["id": id, "path": path]
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping @Sendable (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping @Sendable () -> Void) {
        let info = response.notification.request.content.userInfo
        let action = response.actionIdentifier
        let id = (info["id"] as? String).flatMap(UUID.init(uuidString:))
        let path = info["path"] as? String
        completionHandler()
        Task { @MainActor in
            switch action {
            case Action.open: if let path { NSWorkspace.shared.open(URL(filePath: path)) }
            case Action.showInFinder: if let path { NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)]) }
            default: if let id { Notifier.shared.onClick?(id) }
            }
        }
    }
}
