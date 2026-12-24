import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Reads playlists and manifests, and asks about files.
struct MediaReader: Sendable {
    struct Head: Sendable {
        var url: URL
        var mimeType: String
        var size: Int64?
        var acceptsRanges: Bool
        /// A stream that sends sound for ever.
        var isRadio: Bool
        /// The first bytes. All of them when `isWhole`.
        var start: Data
        var isWhole: Bool
    }
    private struct Enough: Error {}
    private static let headLength = 1 << 16
    private static let largestPlaylist = 20 << 20

    let session: any MediaSession
    let context: RequestContext
    /// Cookies are sent only to the site of this address.
    let root: URL

    func request(_ url: URL, range: ClosedRange<Int64>? = nil) -> URLRequest {
        let headers = range.map { ["Range": "bytes=\($0.lowerBound)-\($0.upperBound)"] } ?? [:]
        return HTTPSupport.redirect(HTTPSupport.request(url, context: context, headers: headers), from: root)
    }

    /// Asks for the first bytes only. A playlist is read to its end when the server sends it whole anyway.
    func head(_ url: URL) async throws -> Head {
        if let head = try await head(request(url, range: 0...Int64(Self.headLength - 1))) { return head }
        guard let head = try await head(request(url)) else { throw HTTPSupport.failure(status: 416) }
        return head
    }

    /// Nil when the server refuses the range.
    private func head(_ request: URLRequest) async throws -> Head? {
        var reply: MediaReply?
        var data = Data()
        var isWhole = true
        do {
            try await session.load(request) { answer in
                guard [200, 206, 416].contains(answer.status) else { throw HTTPSupport.failure(status: answer.status) }
                reply = answer
                if answer.status == 416 { throw Enough() }
            } onData: { part in
                data.append(part)
                let isList = HLSPlaylist.isPlaylist(data) || DASHManifest.isManifest(data)
                if data.count >= (isList ? Self.largestPlaylist : Self.headLength) { throw Enough() }
            }
        } catch is Enough { isWhole = false }
        guard let reply else { throw DownloadFailure.unexpectedReply("The server sent an empty answer.") }
        if reply.status == 416 { return nil }
        let isPart = reply.status == 206
        let size = isPart ? reply.range?.total : reply.length
        return Head(url: reply.url, mimeType: reply.mimeType, size: size, acceptsRanges: isPart && reply.range?.first == 0,
                    isRadio: size == nil && reply.headers.keys.contains { $0.hasPrefix("icy-") },
                    start: data, isWhole: isWhole && (!isPart || size == Int64(data.count)))
    }

    /// A whole small file.
    func document(_ url: URL, range: ClosedRange<Int64>? = nil) async throws -> (data: Data, url: URL) {
        var data = Data()
        var final = url
        try await session.load(request(url, range: range)) { reply in
            guard (200...299).contains(reply.status) else { throw HTTPSupport.failure(status: reply.status) }
            if range != nil, reply.status != 206 { throw Self.noRanges }
            final = reply.url
        } onData: { part in
            data.append(part)
            if data.count > Self.largestPlaylist { throw DownloadFailure.unexpectedReply("The playlist is too long.") }
        }
        return (data, final)
    }

    static let noRanges = DownloadFailure.unexpectedReply("The server did not send the part of the file that was asked for.")

    func playlist(_ url: URL) async throws -> HLSMedia {
        let (data, final) = try await document(url)
        guard case .media(let media) = try HLSPlaylist(data, base: final) else { throw MediaProblem.unsupported }
        return media
    }

    func tracks(of source: MediaSource) async throws -> [MediaTrack] {
        switch source {
        case .file(let url):
            return [MediaTrack(kind: .video, type: url.pathExtension.lowercased(), pieces: [MediaPiece(url: url, isWholeFile: true)])]
        case .hls(let video, let audio):
            var tracks: [MediaTrack] = []
            for (kind, url) in [(MediaTrack.Kind.video, video), (.audio, audio)] {
                guard let url else { continue }
                let media = try await playlist(url)
                try media.check()
                tracks.append(MediaTrack(kind: kind, type: media.type, pieces: media.pieces))
            }
            return tracks
        case .dash(let url, let videoID, let audioID):
            let (data, final) = try await document(url)
            let manifest = try DASHManifest(data, base: final)
            try manifest.check()
            return try [videoID.map { try manifest.track(.video, id: $0) }, audioID.map { try manifest.track(.audio, id: $0) }]
                .compactMap { $0 }
        }
    }

    /// Exact when every length is known, else guessed from the first piece.
    func size(of track: MediaTrack) async -> (bytes: Int64, isEstimate: Bool)? {
        if let known = track.knownSize { return (known, false) }
        guard let piece = track.pieces.first(where: { !$0.isInit }) else { return nil }
        if let length = piece.length, piece.duration > 0 {
            return Int64(bytes: Double(length) / piece.duration * track.duration).map { ($0, true) }
        }
        guard let size = try? await head(piece.url).size else { return nil }
        if piece.isWholeFile { return (size, false) }
        return piece.duration > 0 ? Int64(bytes: Double(size) / piece.duration * track.duration).map { ($0, true) } : nil
    }
}
