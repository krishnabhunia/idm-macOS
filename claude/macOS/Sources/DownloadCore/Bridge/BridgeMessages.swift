import Foundation

/// JSON sent by the browser extension, through the helper, to the app. One JSON object per message, with a `type` field.
/// `id` is chosen by the extension; the answer repeats it.
public enum BrowserMessage: Codable, Hashable, Sendable {
    case hello(id: String, browser: String, extensionVersion: String)
    case download(id: String, CapturedDownload)
    case links(id: String, LinkList)
    case media(id: String, MediaReport)
    /// The user pressed a quality in the "Download this video" panel.
    case downloadMedia(id: String, mediaID: UUID, variantID: String)
    /// "Send a test download" and "Test".
    case ping(id: String)
}

public struct CapturedDownload: Codable, Hashable, Sendable {
    public var url: URL
    public var finalURL: URL?
    public var fileName: String?
    public var mimeType: String?
    public var size: Int64?
    public var referrer: String?
    public var userAgent: String?
    public var cookies: String?
    public var page: URL?
    /// True for "Download with ..." in the right-click menu: filters such as the smallest size do not apply.
    public var askedByUser: Bool
    public init(url: URL, finalURL: URL? = nil, fileName: String? = nil, mimeType: String? = nil, size: Int64? = nil,
                referrer: String? = nil, userAgent: String? = nil, cookies: String? = nil, page: URL? = nil, askedByUser: Bool = false) {
        self.url = url; self.finalURL = finalURL; self.fileName = fileName; self.mimeType = mimeType; self.size = size
        self.referrer = referrer; self.userAgent = userAgent; self.cookies = cookies; self.page = page; self.askedByUser = askedByUser
    }
}

public struct LinkList: Codable, Hashable, Sendable {
    public var page: URL?
    public var links: [Link]
    /// True for "Download selected links": every link starts ticked.
    public var selected: Bool
    public var userAgent: String?
    public var cookies: String?
    public struct Link: Codable, Hashable, Sendable {
        public var url: URL
        public var text: String?
        public init(url: URL, text: String? = nil) { self.url = url; self.text = text }
    }
    public init(page: URL? = nil, links: [Link], selected: Bool = false, userAgent: String? = nil, cookies: String? = nil) {
        self.page = page; self.links = links; self.selected = selected; self.userAgent = userAgent; self.cookies = cookies
    }
}

public struct MediaReport: Codable, Hashable, Sendable {
    public var url: URL
    public var title: String
    public var page: URL?
    public var mimeType: String?
    public var referrer: String?
    public var userAgent: String?
    public var cookies: String?
    public init(url: URL, title: String, page: URL? = nil, mimeType: String? = nil, referrer: String? = nil,
                userAgent: String? = nil, cookies: String? = nil) {
        self.url = url; self.title = title; self.page = page; self.mimeType = mimeType
        self.referrer = referrer; self.userAgent = userAgent; self.cookies = cookies
    }
}

/// JSON sent back to the extension.
public enum AppMessage: Codable, Hashable, Sendable {
    /// Rules the extension applies before it asks. Sent after `hello` and whenever they change.
    case settings(id: String?, CaptureRules)
    /// The app is receiving the file: the browser may cancel its own copy.
    case accepted(id: String)
    /// The browser keeps the download.
    case declined(id: String, reason: DeclineReason)
    /// Qualities for the "Download this video" panel.
    case mediaFound(id: String, FoundMedia)
    case pong(id: String, appVersion: String)
    /// "Let the browser download it": the extension starts this download without capturing it.
    case returnToBrowser(url: URL)
}

public enum DeclineReason: String, Codable, Hashable, Sendable {
    /// Sent by the helper itself when it cannot reach the app.
    case appNotOpen
    /// The user's settings leave this file to the browser.
    case leftToBrowser
    /// A one-time link, a form or a page-made file: only the browser can fetch it.
    case onlyBrowserCanFetch
    case invalidMessage
}

public struct CaptureRules: Codable, Hashable, Sendable {
    public var captures: Bool
    public var fileTypes: [String]
    public var smallestBytes: Int64
    public var excludedSites: [String]
    public var showsVideoButton: Bool
    public init(captures: Bool = true, fileTypes: [String] = [], smallestBytes: Int64 = 0,
                excludedSites: [String] = [], showsVideoButton: Bool = true) {
        self.captures = captures; self.fileTypes = fileTypes; self.smallestBytes = smallestBytes
        self.excludedSites = excludedSites; self.showsVideoButton = showsVideoButton
    }
}
