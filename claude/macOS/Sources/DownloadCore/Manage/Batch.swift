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
    public func urls() -> Result<[URL], Problem> { todo() }
}

public enum LinkExtractor {
    /// Every http and https URL in the text, in order, without repeats and without trailing punctuation.
    public static func urls(in text: String) -> [URL] { todo() }
}

/// Matches `files.example.org`, `*.example.org` and `files.example.org/staff/*`.
public struct SitePattern: Hashable, Sendable {
    public var text: String
    public init(_ text: String) { self.text = text }
    public func matches(_ url: URL) -> Bool { todo() }
    /// Higher is more specific. Used to pick between several matches.
    public var specificity: Int { todo() }
}
