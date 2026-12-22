import Foundation
import IDMBridgeProtocol

struct BrowserRequest: Identifiable {
    fileprivate let incoming: Incoming
    var id: UUID { incoming.id }
    var browser: String { incoming.message.browser }
    private var file: WebFile { incoming.message.files[0] }
    var url: URL { file.url }
    var filename: String? { file.filename }
    var size: Int64? { file.size }
    var isPending: Bool { incoming.isPending }

    /// Call only after form validation. If this returns false the browser has
    /// already taken responsibility and no IDM transfer should be started.
    @discardableResult
    func finish(accepted: Bool) -> Bool { incoming.resolve(accepted: accepted) }
}

struct BrowserMedia: Identifiable, Hashable {
    var id: URL { url }
    let url: URL
    let name: String
    let format: String
    let quality: String?
    let size: Int64?
    let browser: String
}

@MainActor
final class BrowserInbox {
    private let mailboxes: [BrowserMailbox]
    private var open = [UUID: Incoming]()
    private var task: Task<Void, Never>?

    init(mailboxes: [BrowserMailbox]? = nil) {
        if let mailboxes {
            self.mailboxes = mailboxes
            return
        }
        var boxes = [try? BrowserMailbox.local()]
        #if os(macOS)
        boxes.append(BrowserMailbox.sharedSafari())
        #endif
        self.mailboxes = boxes.compactMap { $0 }
    }

    func start(isEnabled: @escaping (String) -> Bool,
               onDownload: @escaping (BrowserRequest) -> Void,
               onMedia: @escaping ([BrowserMedia]) -> Void) {
        task?.cancel()
        mailboxes.forEach { $0.announce(enabled: isEnabled) }
        task = Task { [weak self] in
            var nextAnnouncement = Date().addingTimeInterval(2)
            while !Task.isCancelled {
                if let self {
                    if Date() >= nextAnnouncement {
                        self.mailboxes.forEach { $0.announce(enabled: isEnabled) }
                        nextAnnouncement = Date().addingTimeInterval(2)
                    }
                    self.open = self.open.filter { $0.value.isPending }
                    for mailbox in self.mailboxes {
                        for entry in mailbox.pending(excluding: Set(self.open.keys)) {
                            let message = entry.message
                            guard isEnabled(message.browser) else {
                                entry.resolve(accepted: false)
                                continue
                            }
                            if message.action == "media" {
                                let media = message.files.map { file in
                                    BrowserMedia(url: file.url, name: file.filename ?? file.url.lastPathComponent,
                                        format: file.format ?? file.url.pathExtension.uppercased(),
                                        quality: file.quality, size: file.size, browser: message.browser)
                                }
                                if entry.resolve(accepted: true) { onMedia(media) }
                            } else {
                                self.open[entry.id] = entry
                                onDownload(BrowserRequest(incoming: entry))
                            }
                        }
                    }
                } else { return }
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        for request in open.values { request.resolve(accepted: false) }
        open.removeAll()
        mailboxes.forEach { $0.endSession() }
    }
}
