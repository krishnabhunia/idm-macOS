import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension Int64 {
    /// One petabyte: more than any real file, and small enough that sums of sizes cannot overflow.
    static let mostBytes: Int64 = 1 << 50

    /// A size or position a server sends. Nil when it makes no sense.
    init?(bytes text: some StringProtocol) {
        guard let value = Int64(text), (0..<Self.mostBytes).contains(value) else { return nil }
        self = value
    }

    /// A size worked out from numbers a server sends. Nil when it makes no sense.
    init?(bytes value: Double) {
        guard let value = Int64(exactly: value.rounded()), (0..<Self.mostBytes).contains(value) else { return nil }
        self = value
    }
}

/// `bytes 0-99/1234`, `bytes 0-99/*` or `bytes */1234`
struct ContentRange: Equatable {
    var start: Int64?
    /// Inclusive.
    var end: Int64?
    var total: Int64?

    init?(_ header: String) {
        let parts = header.lowercased().split { $0 == " " || $0 == "/" }
        guard parts.count == 3, parts[0] == "bytes" else { return nil }
        total = Int64(bytes: parts[2])
        guard total != nil || parts[2] == "*" else { return nil }
        if parts[1] == "*" { return }
        let ends = parts[1].split(separator: "-").map { Int64(bytes: $0) }
        guard ends.count == 2, let start = ends[0], let end = ends[1], start <= end, end < total ?? .max else { return nil }
        self.start = start
        self.end = end
    }
}

/// What a transfer needs to know from an answer.
struct HTTPReply {
    var status: Int
    var url: URL
    /// Bytes in this answer's body, when they can be trusted.
    var length: Int64?
    var range: ContentRange?
    var mimeType: String?
    var disposition: String?
    var validator: ResourceValidator
    /// From `WWW-Authenticate`.
    var realm: String?

    init(_ response: HTTPURLResponse, asked: URL) {
        func header(_ name: String) -> String? { response.value(forHTTPHeaderField: name) }
        status = response.statusCode
        url = response.url ?? asked
        let encoding = header("Content-Encoding")?.lowercased() ?? "identity"
        // URLSession unpacks compressed answers, so their length and ranges say nothing about the file.
        if encoding == "identity" || encoding.isEmpty {
            length = header("Content-Length").flatMap { Int64(bytes: $0) }
            range = header("Content-Range").flatMap(ContentRange.init)
        }
        mimeType = header("Content-Type").map { $0.prefix { $0 != ";" }.trimmingCharacters(in: .whitespaces).lowercased() }
        disposition = header("Content-Disposition")
        validator = ResourceValidator(etag: header("ETag"), lastModified: header("Last-Modified"))
        if let login = header("WWW-Authenticate"), let start = login.range(of: "realm=\"", options: .caseInsensitive) {
            realm = String(login[start.upperBound...].prefix { $0 != "\"" })
        }
    }

    /// A 206 that holds the file from `position` on.
    func isPart(from position: Int64) -> Bool { status == 206 && range?.start == position }
    var isEmptyFile: Bool { (status == 416 && range?.total == 0) || (status == 200 && length == 0) }
    /// The server refused the request, perhaps only because it asked for a range, or sent a part without the size of the file:
    /// then nothing tells whether that part is all of it.
    var mayDislikeRanges: Bool {
        [400, 403, 405, 406, 416, 501].contains(status) || (status == 206 && (range?.start == nil || range?.total == nil))
    }

    var probe: ProbeResult {
        let isRanged = status == 206 && range?.start != nil
        return ProbeResult(finalURL: url, suggestedName: FileNames.suggested(disposition: disposition, url: url, mimeType: mimeType),
                           mimeType: mimeType, totalBytes: isEmptyFile ? 0 : isRanged ? range?.total : length,
                           acceptsRanges: isRanged, validator: validator)
    }

    /// Throws unless the answer can be the file.
    func check() throws {
        guard status == 200 || status == 206 || isEmptyFile else {
            guard (200...299).contains(status) else { throw HTTPSupport.failure(status: status, realm: realm) }
            throw DownloadFailure.unexpectedReply("The server sent no file (status \(status)).")
        }
    }

    /// Throws for a web page where `asked` clearly names another kind of file: usually a login or error page.
    func checkIsNotPage(insteadOf asked: URL) throws {
        guard mimeType == "text/html" || mimeType == "application/xhtml+xml", disposition == nil,
              Self.binaryTypes.contains(asked.pathExtension.lowercased()) else { return }
        throw DownloadFailure.unexpectedReply("The server sent a web page instead of the file.")
    }

    private static let binaryTypes = Set(DownloadCategory.defaults(downloads: URL(fileURLWithPath: "/")).flatMap(\.fileTypes)
        + ["apk", "avi", "bin", "deb", "epub", "exe", "gif", "img", "ipa", "jar", "jpeg", "jpg", "m4v", "mpeg", "mpg", "msi", "ogg",
           "opus", "png", "psd", "rpm", "tbz", "tif", "tiff", "txz", "webp", "whl", "wmv", "xip", "zst"])
}
