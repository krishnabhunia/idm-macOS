import Foundation

/// An HLS playlist (RFC 8216): either a list of qualities or a list of pieces.
enum HLSPlaylist: Sendable {
    case master(HLSMaster)
    case media(HLSMedia)

    static func isPlaylist(_ data: Data) -> Bool {
        String(decoding: data.prefix(64), as: UTF8.self).trimmingCharacters(in: ignoredAtStart).hasPrefix("#EXTM3U")
    }

    init(_ data: Data, base: URL) throws(MediaProblem) {
        guard Self.isPlaylist(data) else { throw .unsupported }
        let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: Self.ignoredAtStart) }.filter { !$0.isEmpty }
        if lines.contains(where: { $0.hasPrefix("#EXT-X-STREAM-INF:") }) {
            self = .master(try HLSMaster(lines, base: base))
        } else {
            self = .media(try HLSMedia(lines, base: base))
        }
    }

    private static let ignoredAtStart = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}"))

    /// `KEY=VALUE,KEY="VALUE, WITH COMMA"`
    static func attributes(_ text: Substring) -> [String: String] {
        var result: [String: String] = [:]
        var rest = text
        while let equals = rest.firstIndex(of: "=") {
            let name = rest[..<equals].trimmingCharacters(in: .whitespaces)
            rest = rest[rest.index(after: equals)...]
            if rest.first == "\"" {
                rest = rest.dropFirst()
                let end = rest.firstIndex(of: "\"") ?? rest.endIndex
                result[name] = String(rest[..<end])
                rest = rest[end...].drop { $0 != "," }.dropFirst()
            } else {
                let end = rest.firstIndex(of: ",") ?? rest.endIndex
                result[name] = rest[..<end].trimmingCharacters(in: .whitespaces)
                rest = rest[end...].dropFirst()
            }
        }
        return result
    }
}

struct HLSMaster: Sendable {
    struct Variant: Hashable, Sendable {
        var url: URL
        var bitrate: Int?
        var height: Int?
        var codecs: [String]
        var audioGroup: String?
        var isAudioOnly: Bool { height == nil && !codecs.isEmpty && codecs.allSatisfy(MediaCodecs.isAudio) }
    }
    struct Rendition: Hashable, Sendable {
        var group: String
        /// Nil when this sound is already inside the video pieces.
        var url: URL?
        var isDefault: Bool
        var isAutoselected: Bool
    }

    var variants: [Variant] = []
    var audio: [Rendition] = []
    var isProtected = false
    /// Every playlist it names, also subtitles and other languages.
    var parts: [URL] = []

    init(_ lines: [String], base: URL) throws(MediaProblem) {
        var pending: [String: String]?
        for line in lines {
            if let text = line.value(of: "#EXT-X-STREAM-INF:") {
                pending = HLSPlaylist.attributes(text)
            } else if let text = line.value(of: "#EXT-X-MEDIA:") {
                let values = HLSPlaylist.attributes(text)
                addPart(values["URI"], base)
                guard values["TYPE"] == "AUDIO", let group = values["GROUP-ID"] else { continue }
                var url: URL?
                if let uri = values["URI"] { url = try .inPlaylist(uri, base: base) }
                audio.append(Rendition(group: group, url: url, isDefault: values["DEFAULT"] == "YES",
                                       isAutoselected: values["AUTOSELECT"] == "YES"))
            } else if let text = line.value(of: "#EXT-X-I-FRAME-STREAM-INF:") {
                addPart(HLSPlaylist.attributes(text)["URI"], base)
            } else if let text = line.value(of: "#EXT-X-SESSION-KEY:") {
                if HLSMedia.isProtected(HLSPlaylist.attributes(text)) { isProtected = true }
            } else if !line.hasPrefix("#"), let values = pending {
                pending = nil
                addPart(line, base)
                let size = (values["RESOLUTION"] ?? "").lowercased().split(separator: "x").compactMap { Int($0) }
                variants.append(Variant(
                    url: try .inPlaylist(line, base: base),
                    bitrate: MediaCodecs.bitrate(values["AVERAGE-BANDWIDTH"]) ?? MediaCodecs.bitrate(values["BANDWIDTH"]),
                    height: size.count == 2 ? size.min() : nil,
                    codecs: MediaCodecs.list(values["CODECS"]), audioGroup: values["AUDIO"]))
            }
        }
    }

    private mutating func addPart(_ text: String?, _ base: URL) {
        if let text, let url = try? URL.inPlaylist(text, base: base), !parts.contains(url) { parts.append(url) }
    }

    /// The separate audio playlist that belongs to a variant, or nil when the sound is inside the video pieces.
    func audioURL(for variant: Variant) -> URL? {
        let group = audio.filter { $0.group == variant.audioGroup }
        let choice = group.first(where: \.isDefault) ?? group.first(where: \.isAutoselected) ?? group.first
        return choice?.url
    }
}

struct HLSMedia: Sendable {
    var pieces: [MediaPiece] = []
    /// What the pieces are. See `MediaTrack.type`.
    var type = "ts"
    var isLive = true
    var isProtected = false

    init(_ lines: [String], base: URL) throws(MediaProblem) {
        var sequence: UInt64 = 0
        var duration = 0.0
        var time = 0.0
        var section = 0
        var range: (length: Int64, offset: Int64?)?
        var previous: (url: URL, end: Int64)?
        var key: (url: URL, iv: [UInt8]?)?
        var map: MediaPiece?
        var isSegmentNext = false

        for line in lines {
            if let text = line.value(of: "#EXTINF:") {
                let seconds = Double(text.prefix { $0 != "," }.trimmingCharacters(in: .whitespaces)) ?? 0
                // This also keeps out "inf" and "nan".
                duration = (0..<1e8).contains(seconds) ? seconds : 0
                isSegmentNext = true
            } else if let text = line.value(of: "#EXT-X-MEDIA-SEQUENCE:") {
                sequence = UInt64(text) ?? 0
            } else if let text = line.value(of: "#EXT-X-BYTERANGE:") {
                range = try Self.byteRange(text)
            } else if line == "#EXT-X-DISCONTINUITY" {
                if !pieces.isEmpty { section += 1 }
            } else if line == "#EXT-X-ENDLIST" {
                isLive = false
            } else if let text = line.value(of: "#EXT-X-KEY:") {
                let values = HLSPlaylist.attributes(text)
                if values["METHOD"] == "NONE" { key = nil; continue }
                if Self.isProtected(values) { isProtected = true; continue }
                guard let uri = values["URI"] else { throw .unsupported }
                // A key address with another scheme belongs to a player of its own.
                guard let url = try? URL.inPlaylist(uri, base: base) else { isProtected = true; continue }
                key = (url, try values["IV"].map(Self.iv))
            } else if let text = line.value(of: "#EXT-X-MAP:") {
                let values = HLSPlaylist.attributes(text)
                guard let uri = values["URI"] else { throw .unsupported }
                var piece = MediaPiece(url: try .inPlaylist(uri, base: base), start: time, isInit: true)
                if let text = values["BYTERANGE"] {
                    let (length, offset) = try Self.byteRange(text[...])
                    piece.range = (offset ?? 0)...((offset ?? 0) + length - 1)
                }
                if map?.url == piece.url && map?.range == piece.range { continue }
                if map != nil, pieces.last?.section == section { section += 1 }
                map = piece
                piece.section = section
                piece.key = key.map { PieceKey(url: $0.url, iv: $0.iv ?? Self.iv(sequence)) }
                pieces.append(piece)
            } else if !line.hasPrefix("#"), isSegmentNext {
                var piece = MediaPiece(url: try .inPlaylist(line, base: base), start: time, duration: duration, section: section)
                if let given = range {
                    // Without an offset the range follows the one before it.
                    let next = previous.flatMap { $0.url == piece.url ? $0.end : nil } ?? 0
                    let offset = given.offset ?? next
                    piece.range = offset...(offset + given.length - 1)
                    previous = (piece.url, offset + given.length)
                }
                piece.key = key.map { PieceKey(url: $0.url, iv: $0.iv ?? Self.iv(sequence)) }
                pieces.append(piece)
                time += duration
                sequence &+= 1
                range = nil
                isSegmentNext = false
            }
        }
        guard let first = pieces.first(where: { !$0.isInit }) else { throw isLive ? .live : .unsupported }
        type = try Self.type(of: first.url, hasMap: map != nil)
    }

    /// Throws what keeps this stream from being downloaded.
    func check() throws(MediaProblem) {
        if isProtected { throw .protected }
        if isLive { throw .live }
        if !PieceCipher.isAvailable, pieces.contains(where: { $0.key != nil }) { throw .unsupported }
    }

    /// Only whole-piece AES-128 with an openly served key can be read. Everything else is copy protection.
    static func isProtected(_ key: [String: String]) -> Bool {
        let method = key["METHOD"] ?? ""
        return method != "NONE" && (method != "AES-128" || (key["KEYFORMAT"] ?? "identity") != "identity")
    }

    /// Without an `IV`, the number of the piece is used (RFC 8216, 5.2).
    static func iv(_ sequence: UInt64) -> [UInt8] {
        [UInt8](repeating: 0, count: 8) + (0..<8).map { UInt8(truncatingIfNeeded: sequence >> (56 - 8 * UInt64($0))) }
    }

    private static func iv(_ text: String) throws(MediaProblem) -> [UInt8] {
        let digits = Array(text.lowercased().hasPrefix("0x") ? text.dropFirst(2) : text[...])
        guard digits.count == 32 else { throw .unsupported }
        let bytes = stride(from: 0, to: 32, by: 2).compactMap { UInt8(String(digits[$0..<$0 + 2]), radix: 16) }
        guard bytes.count == 16 else { throw .unsupported }
        return bytes
    }

    /// `length[@offset]`
    private static func byteRange(_ text: Substring) throws(MediaProblem) -> (length: Int64, offset: Int64?) {
        let parts = text.split(separator: "@").map { Int64($0.trimmingCharacters(in: .whitespaces)) }
        guard let first = parts.first, let length = first, length > 0, length < 1 << 40 else { throw .unsupported }
        guard parts.count > 1 else { return (length, nil) }
        guard let offset = parts[1], (0..<(1 << 50)).contains(offset) else { throw .unsupported }
        return (length, offset)
    }

    private static func type(of url: URL, hasMap: Bool) throws(MediaProblem) -> String {
        if hasMap { return "mp4" }
        switch url.pathExtension.lowercased() {
        case "aac", "adts": return "aac"
        case "mp3": return "mp3"
        case "mp4", "m4s", "m4v", "m4a", "cmfv", "cmfa": return "mp4"
        case "vtt", "webvtt", "ac3", "ec3": throw .unsupported
        default: return "ts"
        }
    }
}

private extension String {
    func value(of tag: String) -> Substring? { hasPrefix(tag) ? dropFirst(tag.count) : nil }
}
