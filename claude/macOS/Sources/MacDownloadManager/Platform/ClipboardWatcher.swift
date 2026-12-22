import AppKit
import DownloadCore

/// Notices download URLs that are copied in other apps.
@MainActor
final class ClipboardWatcher {
    /// Marks what this app copied itself, so that it isn't offered as a new download. Other apps ignore it.
    private static let ownCopy = NSPasteboard.PasteboardType(AppIdentity.bundleIdentifier + ".copy")
    private var lastChange = NSPasteboard.general.changeCount

    static func copy(_ text: String) {
        let clipboard = NSPasteboard.general
        clipboard.declareTypes([.string, ownCopy], owner: nil)
        clipboard.setString(text, forType: .string)
        clipboard.setString("", forType: ownCopy)
    }

    /// A URL copied since the last call, when its file type belongs to a category. Call once a second.
    func newURL(isOn: Bool, categories: [DownloadCategory]) -> URL? {
        let clipboard = NSPasteboard.general
        guard clipboard.changeCount != lastChange else { return nil }
        lastChange = clipboard.changeCount
        guard isOn, clipboard.availableType(from: [Self.ownCopy]) == nil,
              let text = clipboard.string(forType: .string) else { return nil }
        return Self.downloadURL(in: text, categories: categories)
    }

    /// Only a clipboard that holds one URL and nothing else: text that merely mentions one is not a wish to download.
    static func downloadURL(in text: String, categories: [DownloadCategory]) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count < 8192, !text.contains(where: \.isWhitespace), let url = URL(string: text),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host() != nil else { return nil }
        let type = url.pathExtension.lowercased()
        return !type.isEmpty && categories.contains { $0.fileTypes.contains(type) } ? url : nil
    }
}
