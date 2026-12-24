import Foundation

/// "lecture-*.pdf" with a range, for the "Numbered URLs" window (board B8).
public struct NumberedPattern: Hashable, Sendable {
    public enum Range: Hashable, Sendable {
        /// `digits` pads with zeros: 2 gives 01, 02.
        case numbers(from: Int, to: Int, digits: Int)
        case letters(from: Character, to: Character)
    }
    /// Contains exactly one `*`.
    public var pattern: String
    public var range: Range
    public init(pattern: String, range: Range) { self.pattern = pattern; self.range = range }

    public enum Problem: Error, Hashable, Sendable { case noStar, notAURL, emptyRange, tooMany(limit: Int) }
    public static let limit = 10_000

    /// Works in either direction (12 down to 1).
    public func urls() -> Result<[URL], Problem> {
        let parts = pattern.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "*", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return .failure(.noStar) }
        return values().flatMap { values in
            let urls = values.compactMap { URL(string: parts[0] + $0 + parts[1]) }.filter(\.isWeb)
            return urls.count == values.count ? .success(urls) : .failure(.notAURL)
        }
    }

    private func values() -> Result<[String], Problem> {
        switch range {
        case .numbers(let from, let to, let digits):
            guard from >= 0, to >= 0 else { return .failure(.emptyRange) }
            guard abs(to - from) < Self.limit else { return .failure(.tooMany(limit: Self.limit)) }
            return .success(stride(from: from, through: to, by: from <= to ? 1 : -1).map { number in
                let text = String(number)
                return String(repeating: "0", count: max(0, min(digits, 20) - text.count)) + text
            })
        case .letters(let from, let to):
            guard let first = from.asciiValue, let last = to.asciiValue, from.isLetter, to.isLetter,
                  from.isUppercase == to.isUppercase else { return .failure(.emptyRange) }
            return .success(stride(from: Int(first), through: Int(last), by: first <= last ? 1 : -1)
                .map { String(UnicodeScalar(UInt8($0))) })
        }
    }
}

public enum LinkExtractor {
    /// Every http and https URL in the text, in order, without repeats and without trailing punctuation.
    public static func urls(in text: String) -> [URL] {
        // A new URL straight after a comma or semicolon starts the next link. After a slash it belongs to the first one.
        let link = /(?:(?![,;]https?:\/\/)[^\s<>"`{}|\\^“”„«»])+/.ignoresCase()
        var seen: Set<String> = []
        return text.matches(of: /https?:\/\//.ignoresCase()).reduce(into: (urls: [URL](), end: text.startIndex)) { found, start in
            guard start.range.lowerBound >= found.end, let match = text[start.range.lowerBound...].prefixMatch(of: link) else { return }
            found.end = match.range.upperBound
            guard let url = URL(string: trimmed(match.output)), url.isWeb, seen.insert(url.absoluteString).inserted else { return }
            found.urls.append(url)
        }.urls
    }

    /// Removes punctuation that belongs to the sentence. A closing bracket stays when the URL also opens it.
    private static func trimmed(_ link: Substring) -> String {
        var link = link
        let pairs: [Character: Character] = [")": "(", "]": "["]
        while let last = link.last {
            if let open = pairs[last] {
                guard link.count(where: { $0 == last }) > link.count(where: { $0 == open }) else { break }
            } else if !".,;:!?'’‘*_…。、".contains(last) { break }
            link.removeLast()
        }
        return String(link)
    }
}

/// Matches `files.example.org`, `*.example.org`, `files.example.org/staff/*` and `files.example.org:8080`.
public struct SitePattern: Hashable, Sendable {
    public var text: String
    public init(_ text: String) { self.text = text }

    public func matches(_ url: URL) -> Bool {
        let (host, port, path) = parts
        guard !host.isEmpty, let urlHost = url.host?.lowercased(), Self.matches(urlHost[...], host[...]) else { return false }
        guard port == nil || port == url.effectivePort else { return false }
        guard !path.isEmpty else { return true }
        let urlPath = url.standardized.path(percentEncoded: false)
        return path.contains("*") ? Self.matches(urlPath[...], path[...]) : urlPath == path || urlPath.hasPrefix(path + "/")
    }

    /// Higher is more specific. Used to pick between several matches. An exact host wins, then the longer host, then the longer path.
    public var specificity: Int {
        let (host, _, path) = parts
        func letters(_ text: String) -> Int { min(999, text.count { $0 != "*" }) }
        return (host.contains("*") ? 0 : 1_000_000) + letters(host) * 1000 + letters(path)
    }

    /// Only when written with `http://`.
    var allowsHTTP: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("http://") }
    var port: Int? { parts.port }

    private var parts: (host: String, port: Int?, path: String) {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let scheme = text.range(of: "://") { text = String(text[scheme.upperBound...]) }
        let slash = text.firstIndex(of: "/") ?? text.endIndex
        var path = String(text[slash...])
        if path.hasSuffix("/") { path.removeLast() }
        var host = text[..<slash].lowercased()
        var port: Int?
        if let match = host.wholeMatch(of: /(\[.*\]|[^:]*):(\d+)/) { (host, port) = (String(match.1), Int(match.2)) }
        return (host.trimmingCharacters(in: ["[", "]"]), port, path)
    }

    /// Exactly the site of a URL, for a login that worked there.
    init?(site url: URL) {
        guard var host = url.host else { return nil }
        if host.contains(":") { host = "[\(host)]" }
        text = (url.scheme?.lowercased() == "http" ? "http://" : "") + host + (url.port.map { ":\($0)" } ?? "")
    }

    /// `*` stands for any text.
    private static func matches(_ text: Substring, _ pattern: Substring) -> Bool {
        guard let first = pattern.first else { return text.isEmpty }
        if first == "*" {
            let rest = pattern.dropFirst()
            return rest.isEmpty || text.indices.contains { matches(text[$0...], rest) }
        }
        return text.first == first && matches(text.dropFirst(), pattern.dropFirst())
    }
}

extension Sequence where Element == SiteLogin {
    /// The most specific login for this URL. A password goes out unencrypted, or to a special port, only when the login says so.
    public func best(for url: URL) -> SiteLogin? {
        filter { login in
            let pattern = SitePattern(login.pattern), scheme = url.scheme?.lowercased()
            return pattern.matches(url) && (scheme == "https" || pattern.allowsHTTP) &&
                (pattern.port != nil || url.effectivePort == (scheme == "https" ? 443 : 80))
        }.max { SitePattern($0.pattern).specificity < SitePattern($1.pattern).specificity }
    }
}

extension Sequence where Element == ServerRule {
    func best(for url: URL) -> ServerRule? {
        filter { SitePattern($0.host).matches(url) }
            .max { SitePattern($0.host).specificity < SitePattern($1.host).specificity }
    }
}
