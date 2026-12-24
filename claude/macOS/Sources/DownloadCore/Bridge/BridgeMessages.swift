import Foundation

// The wire format between the browser extension, the helper and the app.
//
// Every message is one flat JSON object with a `type`. In front of it go 4 bytes with its length, in the computer's own
// byte order: that is what browsers use for native messaging, and the socket between helper and app uses the same.
// Fields marked ? may be left out. URLs are strings, sizes are bytes. Unknown fields are ignored.
//
// From the extension:
//   hello          id, browser ("Chrome", "Edge", "Brave" or "Firefox"), extensionVersion, allowedOnAllSites?
//   download       id, url, finalURL?, fileName?, mimeType?, size?, referrer?, userAgent?, cookies?, page?, askedByUser?
//   links          id, links [{url, text?}], page?, selected?, userAgent?, cookies?
//   media          id, url, title, page?, mimeType?, referrer?, userAgent?, cookies?
//   downloadMedia  id, mediaID, variantID
//   ping           id
//
// To the extension (`id` repeats the id of the message it answers):
//   settings         id?, captures, fileTypes [String], smallestBytes, excludedSites [String], showsVideoButton
//   accepted         id
//   declined         id, reason ("appNotOpen", "leftToBrowser", "onlyBrowserCanFetch" or "invalidMessage")
//   mediaFound       id, media {id, title, isAudio, variants [{id, label, container, size?, sizeIsEstimate, source}], parts? [url], problem?}
//   pong             id, appVersion
//   returnToBrowser  url
//   testDownload     url
//
// `parts` are all playlists that belong to the same stream: the extension does not report them again.
// For private windows the extension leaves out `page` and shortens `referrer` to the file's own site: the app saves both.
//
// `hello` is answered with `settings`; `download`, `links` and `downloadMedia` with `accepted` or `declined`; `media` with
// `mediaFound` or `declined`; `ping` with `pong`. Cookies belong to the host of `url` only and must not go anywhere else.

/// JSON sent by the browser extension, through the helper, to the app. One JSON object per message, with a `type` field.
/// `id` is chosen by the extension; the answer repeats it.
public enum BrowserMessage: Codable, Hashable, Sendable {
    /// `allowedOnAllSites`: the browser lets the extension work on every site. Sent again when that changes.
    case hello(id: String, browser: String, extensionVersion: String, allowedOnAllSites: Bool = false)
    case download(id: String, CapturedDownload)
    case links(id: String, LinkList)
    case media(id: String, MediaReport)
    /// The user pressed a quality in the "Download this video" panel.
    case downloadMedia(id: String, mediaID: UUID, variantID: String)
    /// "Send a test download" and "Test".
    case ping(id: String)

    private enum Kind: String, Codable { case hello, download, links, media, downloadMedia, ping }
    private enum CodingKeys: String, CodingKey {
        case type, id, browser, extensionVersion, allowedOnAllSites, mediaID, variantID
    }

    public var id: String {
        switch self {
        case .hello(let id, _, _, _), .download(let id, _), .links(let id, _), .media(let id, _),
             .downloadMedia(let id, _, _), .ping(let id): id
        }
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let id = try values.decode(String.self, forKey: .id)
        switch try values.decode(Kind.self, forKey: .type) {
        case .hello:
            self = .hello(id: id, browser: try values.decode(String.self, forKey: .browser),
                          extensionVersion: try values.decode(String.self, forKey: .extensionVersion),
                          allowedOnAllSites: try values.decodeIfPresent(Bool.self, forKey: .allowedOnAllSites) ?? false)
        case .download: self = .download(id: id, try CapturedDownload(from: decoder))
        case .links: self = .links(id: id, try LinkList(from: decoder))
        case .media: self = .media(id: id, try MediaReport(from: decoder))
        case .downloadMedia:
            self = .downloadMedia(id: id, mediaID: try values.decode(UUID.self, forKey: .mediaID),
                                  variantID: try values.decode(String.self, forKey: .variantID))
        case .ping: self = .ping(id: id)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        switch self {
        case .hello(_, let browser, let version, let allowed):
            try values.encode(Kind.hello, forKey: .type)
            try values.encode(browser, forKey: .browser)
            try values.encode(version, forKey: .extensionVersion)
            try values.encode(allowed, forKey: .allowedOnAllSites)
        case .download(_, let download):
            try values.encode(Kind.download, forKey: .type)
            try download.encode(to: encoder)
        case .links(_, let list):
            try values.encode(Kind.links, forKey: .type)
            try list.encode(to: encoder)
        case .media(_, let media):
            try values.encode(Kind.media, forKey: .type)
            try media.encode(to: encoder)
        case .downloadMedia(_, let mediaID, let variantID):
            try values.encode(Kind.downloadMedia, forKey: .type)
            try values.encode(mediaID, forKey: .mediaID)
            try values.encode(variantID, forKey: .variantID)
        case .ping: try values.encode(Kind.ping, forKey: .type)
        }
    }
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

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        url = try values.decode(URL.self, forKey: .url)
        finalURL = values.optional(.finalURL)
        fileName = values.optional(.fileName)
        mimeType = values.optional(.mimeType)
        size = values.optional(.size)
        referrer = values.optional(.referrer)
        userAgent = values.optional(.userAgent)
        cookies = values.optional(.cookies)
        page = values.optional(.page)
        askedByUser = values.optional(.askedByUser) ?? false
    }
}

private extension KeyedDecodingContainer {
    /// Nil when the value is missing or not usable: one odd optional field must not cost the whole message.
    func optional<T: Decodable>(_ key: Key) -> T? { (try? decodeIfPresent(T.self, forKey: key)) ?? nil }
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

    /// Links that are not valid URLs are left out.
    public init(from decoder: any Decoder) throws {
        struct Entry: Decodable {
            let link: Link?
            init(from decoder: any Decoder) throws { link = try? Link(from: decoder) }
        }
        let values = try decoder.container(keyedBy: CodingKeys.self)
        links = try values.decode([Entry].self, forKey: .links).compactMap(\.link)
        page = values.optional(.page)
        selected = values.optional(.selected) ?? false
        userAgent = values.optional(.userAgent)
        cookies = values.optional(.cookies)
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
    /// "Send a test download": the extension lets the browser start this download and hands it over like any other.
    case testDownload(url: URL)

    private enum Kind: String, Codable {
        case settings, accepted, declined, mediaFound, pong, returnToBrowser, testDownload
    }
    private enum CodingKeys: String, CodingKey { case type, id, reason, media, appVersion, url }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func id() throws -> String { try values.decode(String.self, forKey: .id) }
        switch try values.decode(Kind.self, forKey: .type) {
        case .settings: self = .settings(id: try values.decodeIfPresent(String.self, forKey: .id), try CaptureRules(from: decoder))
        case .accepted: self = .accepted(id: try id())
        case .declined: self = .declined(id: try id(), reason: try values.decode(DeclineReason.self, forKey: .reason))
        case .mediaFound: self = .mediaFound(id: try id(), try values.decode(FoundMedia.self, forKey: .media))
        case .pong: self = .pong(id: try id(), appVersion: try values.decode(String.self, forKey: .appVersion))
        case .returnToBrowser: self = .returnToBrowser(url: try values.decode(URL.self, forKey: .url))
        case .testDownload: self = .testDownload(url: try values.decode(URL.self, forKey: .url))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .settings(let id, let rules):
            try values.encode(Kind.settings, forKey: .type)
            try values.encodeIfPresent(id, forKey: .id)
            try rules.encode(to: encoder)
        case .accepted(let id):
            try values.encode(Kind.accepted, forKey: .type)
            try values.encode(id, forKey: .id)
        case .declined(let id, let reason):
            try values.encode(Kind.declined, forKey: .type)
            try values.encode(id, forKey: .id)
            try values.encode(reason, forKey: .reason)
        case .mediaFound(let id, let media):
            try values.encode(Kind.mediaFound, forKey: .type)
            try values.encode(id, forKey: .id)
            try values.encode(media, forKey: .media)
        case .pong(let id, let version):
            try values.encode(Kind.pong, forKey: .type)
            try values.encode(id, forKey: .id)
            try values.encode(version, forKey: .appVersion)
        case .returnToBrowser(let url):
            try values.encode(Kind.returnToBrowser, forKey: .type)
            try values.encode(url, forKey: .url)
        case .testDownload(let url):
            try values.encode(Kind.testDownload, forKey: .type)
            try values.encode(url, forKey: .url)
        }
    }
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
