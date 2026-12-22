import Foundation

/// Lists what can be downloaded at one address. Throws a `MediaProblem` when nothing can.
struct MediaInspector {
    let reader: MediaReader
    let joining: MediaJoiners
    /// Filled in as far as possible, so a protected or live stream is still shown as video or audio.
    var found: FoundMedia

    mutating func inspect(_ url: URL) async throws {
        let head = try await reader.head(url)
        if HLSPlaylist.isPlaylist(head.start) {
            let (data, base) = head.isWhole ? (head.start, head.url) : try await reader.document(url)
            switch try HLSPlaylist(data, base: base) {
            case .master(let master): try await inspect(master)
            case .media(let media): try await inspect(media, at: url)
            }
        } else if DASHManifest.isManifest(head.start) {
            let (data, base) = head.isWhole ? (head.start, head.url) : try await reader.document(url)
            try await inspect(DASHManifest(data, base: base), at: url)
        } else {
            try inspectFile(head, at: url)
        }
        // The cookies belong to `url`. `run` is only told the address of the chosen quality, so they must not go along
        // when that one is on another site.
        if found.variants.contains(where: { !Self.isSameSite($0.source.root, url) }) { found.context.cookies = nil }
    }

    // MARK: Ordinary files

    private mutating func inspectFile(_ head: MediaReader.Head, at url: URL) throws {
        let types = ["video/mp4": "mp4", "video/x-m4v": "m4v", "video/quicktime": "mov", "video/webm": "webm",
                     "video/x-matroska": "mkv", "video/mp2t": "ts", "audio/mpeg": "mp3", "audio/mp3": "mp3", "audio/mp4": "m4a",
                     "audio/x-m4a": "m4a", "audio/aac": "aac", "audio/aacp": "aac", "audio/wav": "wav", "audio/x-wav": "wav",
                     "audio/flac": "flac", "audio/x-flac": "flac", "audio/ogg": "ogg", "audio/webm": "webm"]
        let audio = ["mp3", "m4a", "aac", "wav", "flac", "ogg"]
        found.isAudio = head.mimeType.hasPrefix("audio/")
        if head.isRadio { throw MediaProblem.live }
        // Servers often say "octet-stream", but a page or a text is never a video, whatever its name.
        let isGeneric = ["", "application/octet-stream", "binary/octet-stream", "application/mp4"].contains(head.mimeType)
        let isMedia = head.mimeType.hasPrefix("video/") || found.isAudio
        guard isGeneric || isMedia else { throw MediaProblem.unsupported }
        let names = [url, head.url].map { $0.pathExtension.lowercased() }
        guard let container = names.first(where: { Set(types.values).contains($0) }) ?? types[head.mimeType] else {
            throw MediaProblem.unsupported
        }
        if isGeneric { found.isAudio = audio.contains(container) }
        found.variants = [MediaVariant(id: "file", label: "\(found.isAudio ? "Audio" : "Video") \(Self.name(container))",
                                       container: container, size: head.size, source: .file(url))]
    }

    // MARK: HLS

    private mutating func inspect(_ master: HLSMaster) async throws {
        let videos = master.variants.filter { !$0.isAudioOnly }
            .sorted { Self.isBetter(($0.height, $0.codecs, $0.bitrate), ($1.height, $1.codecs, $1.bitrate)) }
        let audios = master.variants.filter(\.isAudioOnly).sorted { ($0.bitrate ?? 0) > ($1.bitrate ?? 0) }
        found.isAudio = videos.isEmpty
        if master.isProtected { throw MediaProblem.protected }

        guard let best = videos.first else {
            guard let first = audios.first else { throw MediaProblem.unsupported }
            let media = try await checked(first.url)
            let container = await joining.audioContainer(media.type)
            for variant in audios {
                add(label: Self.audioLabel(variant.bitrate, container), bitrate: variant.bitrate, container: container,
                    size: Self.size(variant.bitrate, media.pieces), source: .hls(video: nil, audio: variant.url))
            }
            return
        }

        // One quality stands for all: qualities of a stream are encrypted and cut the same way.
        let media = try await checked(best.url)
        let soundURL = master.audioURL(for: best)
        var sound: HLSMedia?
        if let url = soundURL ?? audios.first?.url { sound = try await checked(url) }

        for variant in videos {
            let audioURL = master.audioURL(for: variant)
            let container = await joining.videoContainer(media.type, separateAudio: audioURL.map { _ in sound?.type ?? "mp4" })
            add(label: Self.videoLabel(variant.height, variant.bitrate, container), height: variant.height, bitrate: variant.bitrate,
                container: container, size: Self.size(variant.bitrate, media.pieces), source: .hls(video: variant.url, audio: audioURL))
        }
        if let sound, let url = soundURL ?? audios.first?.url {
            let container = await joining.audioContainer(sound.type)
            let size = await reader.size(of: MediaTrack(kind: .audio, type: sound.type, pieces: sound.pieces))
            add(label: Self.audioLabel(nil, container), container: container, size: size, source: .hls(video: nil, audio: url))
        }
    }

    private mutating func inspect(_ media: HLSMedia, at url: URL) async throws {
        found.isAudio = ["aac", "mp3"].contains(media.type)
        try media.check()
        var height: Int?
        if let header = media.pieces.first, header.isInit, header.key == nil,
           let data = try? await reader.document(header.url, range: header.range).data {
            let tracks = FragmentedMP4.tracks(in: data).values
            found.isAudio = !tracks.isEmpty && !tracks.contains(where: \.isVideo)
            height = tracks.compactMap { track in track.width.flatMap { width in track.height.map { min(width, $0) } } }.first
        }
        let kind = found.isAudio ? MediaTrack.Kind.audio : .video
        let size = await reader.size(of: MediaTrack(kind: kind, type: media.type, pieces: media.pieces))
        if found.isAudio {
            let container = await joining.audioContainer(media.type)
            add(label: Self.audioLabel(nil, container), container: container, size: size, source: .hls(video: nil, audio: url))
        } else {
            let container = await joining.videoContainer(media.type, separateAudio: nil)
            add(label: Self.videoLabel(height, nil, container), height: height, container: container, size: size,
                source: .hls(video: url, audio: nil))
        }
    }

    private func checked(_ url: URL) async throws -> HLSMedia {
        let media = try await reader.playlist(url)
        try media.check()
        return media
    }

    // MARK: DASH

    private mutating func inspect(_ manifest: DASHManifest, at url: URL) async throws {
        found.isAudio = manifest.isAudio
        try manifest.check()
        let videos = manifest.videos.sorted { Self.isBetter(($0.height, $0.codecs, $0.bitrate), ($1.height, $1.codecs, $1.bitrate)) }
        let audios = manifest.audios
        func size(_ bitrate: Int?) -> (bytes: Int64, isEstimate: Bool)? {
            guard let bitrate, let duration = manifest.duration else { return nil }
            return (Int64(Double(bitrate) * duration / 8), true)
        }

        for video in videos {
            // Reading the pieces now shows whether this form of manifest can be downloaded at all.
            _ = try manifest.track(.video, id: video.id)
            let audio = video.hasSound ? nil : audios.first
            let container = await joining.videoContainer(video.type, separateAudio: audio?.type)
            add(label: Self.videoLabel(video.height, video.bitrate, container), height: video.height, bitrate: video.bitrate,
                container: container, size: size(video.bitrate.map { $0 + (audio?.bitrate ?? 0) }),
                source: .dash(manifest: url, videoID: video.id, audioID: audio?.id))
        }
        for audio in videos.isEmpty ? audios : Array(audios.prefix(1)) {
            _ = try manifest.track(.audio, id: audio.id)
            let container = await joining.audioContainer(audio.type)
            add(label: Self.audioLabel(videos.isEmpty ? audio.bitrate : nil, container), bitrate: audio.bitrate, container: container,
                size: size(audio.bitrate), source: .dash(manifest: url, videoID: nil, audioID: audio.id))
        }
    }

    // MARK: Names, order, sizes

    /// Two entries with one name would only puzzle the user, so the first, better one stays.
    private mutating func add(label: String, height: Int? = nil, bitrate: Int? = nil, container: String,
                              size: (bytes: Int64, isEstimate: Bool)?, source: MediaSource) {
        guard !found.variants.contains(where: { $0.label == label }) else { return }
        found.variants.append(MediaVariant(id: "\(found.variants.count + 1)", label: label, height: height, bitrate: bitrate,
                                           container: container, size: size?.bytes, sizeIsEstimate: size?.isEstimate ?? false,
                                           source: source))
    }

    private static func isBetter(_ a: (height: Int?, codecs: [String], bitrate: Int?),
                                 _ b: (height: Int?, codecs: [String], bitrate: Int?)) -> Bool {
        (a.height ?? 0, -MediaCodecs.rank(a.codecs), a.bitrate ?? 0) > (b.height ?? 0, -MediaCodecs.rank(b.codecs), b.bitrate ?? 0)
    }

    /// "1080p MP4"
    private static func videoLabel(_ height: Int?, _ bitrate: Int?, _ container: String) -> String {
        let quality = height.map { "\($0)p" } ?? bitrate.map { "\($0 / 1000) kbps" } ?? "Video"
        return "\(quality) \(name(container))"
    }

    /// "256 kbps", or "Audio M4A" when there is nothing to choose between.
    private static func audioLabel(_ bitrate: Int?, _ container: String) -> String {
        bitrate.map { "\(Int((Double($0) / 1000).rounded())) kbps" } ?? "Audio \(name(container))"
    }

    private static func name(_ container: String) -> String { container == "webm" ? "WebM" : container.uppercased() }

    private static func size(_ bitrate: Int?, _ pieces: [MediaPiece]) -> (bytes: Int64, isEstimate: Bool)? {
        bitrate.map { (Int64(Double($0) * pieces.reduce(0) { $0 + $1.duration } / 8), true) }
    }

    private static func isSameSite(_ a: URL?, _ b: URL) -> Bool {
        a?.scheme == b.scheme && a?.host?.lowercased() == b.host?.lowercased() && a?.port == b.port
    }
}
