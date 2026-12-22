import Foundation

/// So the readers below can throw what is wrong with a stream.
extension MediaProblem: Error {}

/// One request of a stream: a segment, or the header that segments need before them.
struct MediaPiece: Hashable, Sendable {
    var url: URL
    /// Bytes of `url` to ask for. Nil means all of it.
    var range: ClosedRange<Int64>?
    /// Seconds from the start of the stream.
    var start: Double = 0
    var duration: Double = 0
    /// Goes up where the timestamps may start again (HLS discontinuity, new DASH period).
    var section = 0
    var isInit = false
    /// A complete file, which may be very large. It is fetched in parts when the server allows it.
    var isWholeFile = false
    var key: PieceKey?

    var length: Int64? { range.map { $0.upperBound - $0.lowerBound + 1 } }
}

/// Plain AES-128 encryption of whole pieces, with a key anyone who can read the playlist can fetch.
struct PieceKey: Hashable, Sendable {
    var url: URL
    var iv: [UInt8]
}

struct MediaTrack: Hashable, Sendable {
    enum Kind: String, Hashable, Sendable { case video, audio }
    /// A track with both picture and sound counts as video.
    var kind: Kind
    /// What the pieces are: ts, mp4, webm, aac or mp3.
    var type: String
    var pieces: [MediaPiece]

    var duration: Double { pieces.reduce(0) { $0 + $1.duration } }
    /// Exact size, when the playlist gives the byte range of every piece.
    var knownSize: Int64? {
        pieces.reduce(Int64(0)) { sum, piece in sum.flatMap { total in piece.length.map { total + $0 } } }
    }
}

enum MediaCodecs {
    /// Bits per second as a playlist says. Nil when it makes no sense.
    static func bitrate(_ text: String?) -> Int? {
        text.flatMap { Int($0) }.flatMap { (1..<1_000_000_000_000).contains($0) ? $0 : nil }
    }

    static func isAudio(_ codec: String) -> Bool {
        let audio = ["mp4a", "ac-3", "ec-3", "ac-4", "opus", "flac", "alac", "mp3", "vorbis"]
        return audio.contains { codec.lowercased().hasPrefix($0) }
    }

    /// Lower plays on more Macs. An empty list is treated as H.264, which is by far the most common.
    static func rank(_ codecs: [String]) -> Int {
        guard let video = codecs.first(where: { !isAudio($0) })?.lowercased() else { return 0 }
        if video.hasPrefix("avc") { return 0 }
        return video.hasPrefix("hvc1") || video.hasPrefix("hev1") ? 1 : 2
    }

    static func list(_ text: String?) -> [String] {
        (text ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    }
}

extension URL {
    /// A link inside a playlist or manifest. Only web addresses: a playlist must not make the app read local files.
    static func inPlaylist(_ text: String, base: URL) throws(MediaProblem) -> URL {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines), relativeTo: base)?.absoluteURL,
              url.isWeb else { throw .unsupported }
        return url
    }

}
