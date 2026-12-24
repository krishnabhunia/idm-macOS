import Foundation

/// One quality of a video or audio found on a page (boards B9 and B10).
public struct MediaVariant: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    /// "1080p MP4", "Audio M4A", "256 kbps"
    public var label: String
    public var height: Int?
    public var bitrate: Int?
    /// File extension of the finished file: mp4, m4a, webm or ts.
    public var container: String
    public var size: Int64?
    public var sizeIsEstimate: Bool
    public var source: MediaSource

    public init(id: String, label: String, height: Int? = nil, bitrate: Int? = nil, container: String,
                size: Int64? = nil, sizeIsEstimate: Bool = false, source: MediaSource) {
        self.id = id; self.label = label; self.height = height; self.bitrate = bitrate; self.container = container
        self.size = size; self.sizeIsEstimate = sizeIsEstimate; self.source = source
    }
}

public enum MediaSource: Codable, Hashable, Sendable {
    /// An ordinary file.
    case file(URL)
    /// An HLS media playlist, with a separate audio playlist when the stream has one.
    case hls(video: URL?, audio: URL?)
    /// DASH representations, by their ids in the manifest.
    case dash(manifest: URL, videoID: String?, audioID: String?)
}

public enum MediaProblem: String, Codable, Hashable, Sendable {
    case protected, live, unsupported
}

public struct FoundMedia: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var title: String
    public var isAudio: Bool
    public var page: URL?
    public var context: RequestContext
    /// Best first. Empty when `problem` is set.
    public var variants: [MediaVariant]
    public var problem: MediaProblem?
    /// Every playlist this stream is made of, also subtitles, other languages and qualities that are not offered.
    /// A page that loads one of them does not show another video.
    public var parts: [URL]
    public init(id: UUID = UUID(), title: String, isAudio: Bool = false, page: URL? = nil, context: RequestContext = .init(),
                variants: [MediaVariant] = [], problem: MediaProblem? = nil, parts: [URL] = []) {
        self.id = id; self.title = title; self.isAudio = isAudio; self.page = page; self.context = context
        self.variants = variants; self.problem = problem; self.parts = parts
    }
}

/// What a stream download has to fetch, and how far it is.
public struct MediaPlan: Codable, Hashable, Sendable {
    public var source: MediaSource
    public var container: String
    public var videoPieces: Int
    public var videoPiecesDone: Int
    public var audioPieces: Int
    public var audioPiecesDone: Int
    public init(source: MediaSource, container: String, videoPieces: Int = 0, videoPiecesDone: Int = 0,
                audioPieces: Int = 0, audioPiecesDone: Int = 0) {
        self.source = source; self.container = container; self.videoPieces = videoPieces
        self.videoPiecesDone = videoPiecesDone; self.audioPieces = audioPieces; self.audioPiecesDone = audioPiecesDone
    }
    public var fraction: Double? {
        let all = videoPieces + audioPieces
        return all > 0 ? Double(videoPiecesDone + audioPiecesDone) / Double(all) : nil
    }
}
