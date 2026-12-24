import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One start of a stream download: fetch the pieces, write them one after another, join.
struct MediaRun: Sendable {
    /// A piece of one track, and the file it is kept in.
    private struct Work: Sendable {
        var kind: MediaTrack.Kind
        var piece: MediaPiece
        var name: String
    }
    private struct WrongLength: Error {}
    private struct Assembled { var kind: MediaTrack.Kind; var file: URL; var type: String }

    private static let atOnce = 6
    private static let retries = 5
    private static let partLength: Int64 = 8 << 20
    /// The list of the parts of a larger file would fill the memory.
    private static let mostInParts: Int64 = 1 << 40
    private static let needsFFmpeg = DownloadFailure.joiningFailed(
        "The picture and the sound of this video are separate, and joining them needs FFmpeg. "
            + "Install it with Homebrew (brew install ffmpeg), then try again.")

    let request: MediaRequest
    let reader: MediaReader
    let limiter: any SpeedLimiting
    let joining: MediaJoiners
    let retryDelay: @Sendable (Int) -> Duration
    let onEvent: @Sendable (MediaEvent) -> Void

    func run() async throws -> URL {
        let tracks = try await plannedTracks()
        // Better to say this now than after two gigabytes.
        if tracks.count > 1, await joining.able(tracks.map(\.type), container: request.plan.container).isEmpty { throw Self.needsFFmpeg }

        let progress = MediaProgress(plan: request.plan, tracks: tracks, onEvent: onEvent)
        do {
            let work = try await unfinished(tracks, progress)
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    while true {
                        await progress.report()
                        try await Task.sleep(for: .milliseconds(250))
                    }
                }
                group.addTask {
                    // Headers first: they show whether later parts fit to the first one.
                    try await fetch(work.filter(\.piece.isInit), progress)
                    for track in tracks { try checkHeaders(of: track) }
                    try await fetch(work.filter { !$0.piece.isInit }, progress)
                }
                try await group.next()
                group.cancelAll()
            }
            await progress.report()
            onEvent(.joining)
            return try await finish(tracks.map(assemble))
        } catch {
            if Self.isDiskFull(error) {
                let missing = await (progress.estimatedTotal ?? 0) - progress.receivedBytes
                throw DownloadFailure.diskFull(needed: max(missing, Self.partLength), available: freeSpace)
            }
            throw error
        }
    }

    /// Every problem as the kind of error the rest of the app expects.
    static func reported(_ error: any Error) -> any Error {
        if error is CancellationError || Task.isCancelled { return CancellationError() }
        switch error {
        case MediaProblem.protected: return DownloadFailure.protectedMedia
        case MediaProblem.live: return DownloadFailure.unsupportedMedia("This stream is live and has no end.")
        case MediaProblem.unsupported: return DownloadFailure.unsupportedMedia("This kind of stream is not supported.")
        case is WrongLength: return DownloadFailure.unexpectedReply("A piece of the stream arrived incomplete.")
        case let error as CocoaError: return DownloadFailure.cannotWrite(error.localizedDescription)
        default: return HTTPSupport.failure(error)
        }
    }

    // MARK: Planning

    private func plannedTracks() async throws -> [MediaTrack] {
        var tracks = try await retrying { try await reader.tracks(of: request.plan.source) }
        for index in tracks.indices { tracks[index].pieces = try await inParts(tracks[index].pieces) }
        return tracks
    }

    /// Cuts complete files into ranges, so that they too can be continued and use several connections.
    private func inParts(_ pieces: [MediaPiece]) async throws -> [MediaPiece] {
        var result: [MediaPiece] = []
        for piece in pieces {
            guard piece.isWholeFile else { result.append(piece); continue }
            let head = try await retrying { try await reader.head(piece.url) }
            guard head.acceptsRanges, let size = head.size, (1...Self.mostInParts).contains(size) else { result.append(piece); continue }
            for start in stride(from: 0, to: size, by: Int(Self.partLength)) {
                var part = piece
                part.range = start...min(start + Self.partLength, size) - 1
                part.start += piece.duration * Double(start) / Double(size)
                part.duration = piece.duration * Double(part.length ?? 0) / Double(size)
                result.append(part)
            }
        }
        return result
    }

    /// What still has to be fetched. Clears the folder when its pieces belong to something else.
    private func unfinished(_ tracks: [MediaTrack], _ progress: MediaProgress) async throws -> [Work] {
        // Names of servers and queries change with every visit; paths, ranges and lengths tell the pieces apart.
        let list = try JSONEncoder().encode(tracks.map { track in
            [track.kind.rawValue] + track.pieces.map { "\($0.url.path) \($0.range?.description ?? "") \($0.duration)" }
        })
        let folder = request.workFolder
        let listFile = folder.appendingPathComponent("pieces.json")
        if (try? Data(contentsOf: listFile)) != list {
            if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try list.write(to: listFile, options: .atomic)
        }

        var result: [Work] = []
        for track in tracks {
            if let whole = assembled(track.kind) {
                await progress.finishedTrack(track.kind, bytes: Self.size(whole.file) ?? 0)
                continue
            }
            for (index, piece) in track.pieces.enumerated() {
                let work = Work(kind: track.kind, piece: piece, name: Self.name(track.kind, index))
                if let size = Self.size(folder.appendingPathComponent(work.name)) {
                    await progress.finished(piece, track.kind, name: work.name, bytes: size)
                } else {
                    result.append(work)
                }
            }
        }
        // Picture and sound side by side, from the beginning.
        return result.enumerated().sorted { ($0.element.piece.start, $0.offset) < ($1.element.piece.start, $1.offset) }.map(\.element)
    }

    private static func name(_ kind: MediaTrack.Kind, _ index: Int) -> String { "\(kind.rawValue)-\(index)" }

    private static func size(_ file: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size].flatMap { ($0 as? NSNumber)?.int64Value }
    }

    // MARK: Fetching

    private func fetch(_ work: [Work], _ progress: MediaProgress) async throws {
        let keys = try await keys(for: work)
        try await withThrowingTaskGroup(of: Void.self) { group in
            var rest = work.makeIterator()
            for _ in 0..<Self.atOnce {
                if let next = rest.next() { group.addTask { try await fetch(next, keys, progress) } }
            }
            while try await group.next() != nil {
                if let next = rest.next() { group.addTask { try await fetch(next, keys, progress) } }
            }
        }
    }

    private func keys(for work: [Work]) async throws -> [URL: [UInt8]] {
        var keys: [URL: [UInt8]] = [:]
        for url in work.compactMap(\.piece.key?.url) where keys[url] == nil {
            let key = try await retrying { try await reader.document(url).data }
            guard key.count == 16 else { throw DownloadFailure.unexpectedReply("The key of this stream could not be read.") }
            keys[url] = [UInt8](key)
        }
        return keys
    }

    /// The file gets its final name only when everything is in it, so a file with that name is always complete.
    private func fetch(_ work: Work, _ keys: [URL: [UInt8]], _ progress: MediaProgress) async throws {
        let target = request.workFolder.appendingPathComponent(work.name)
        let partial = target.appendingPathExtension("part")
        try await retrying {
            do { try await receive(work, into: partial, progress) } catch {
                await progress.dropped(work.name)
                throw error
            }
        }
        if let key = work.piece.key {
            try PieceCipher.decrypt(Data(contentsOf: partial), key: keys[key.url] ?? [], iv: key.iv).write(to: partial, options: .atomic)
        }
        try FileManager.default.moveItem(at: partial, to: target)
        await progress.finished(work.piece, work.kind, name: work.name, bytes: Self.size(target) ?? 0)
    }

    private func receive(_ work: Work, into file: URL, _ progress: MediaProgress) async throws {
        let piece = work.piece
        try Data().write(to: file)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        var expected = piece.length
        var count: Int64 = 0
        try await reader.session.load(reader.request(piece.url, range: piece.range)) { reply in
            guard (200...299).contains(reply.status) else { throw HTTPSupport.failure(status: reply.status) }
            if let range = piece.range {
                guard reply.status == 206, reply.range?.first == range.lowerBound else { throw MediaReader.noRanges }
            } else {
                expected = reply.length
            }
        } onData: { data in
            try await limiter.acquire(data.count, for: request.id)
            try handle.write(contentsOf: data)
            count += Int64(data.count)
            await progress.received(data.count, of: work.name)
        }
        if let expected, expected != count { throw WrongLength() }
    }

    private func retrying<T: Sendable>(_ action: () async throws -> T) async throws -> T {
        var tries = 0
        while true {
            do { return try await action() } catch {
                let isTemporary = error is WrongLength || (!(error is MediaProblem) && HTTPSupport.failure(error).isTemporary)
                guard isTemporary, tries < Self.retries else { throw error }
                tries += 1
                try await Task.sleep(for: retryDelay(tries))
            }
        }
    }

    // MARK: Putting together

    /// A track that an earlier run already wrote as one file.
    private func assembled(_ kind: MediaTrack.Kind) -> Assembled? {
        let files = (try? FileManager.default.contentsOfDirectory(at: request.workFolder, includingPropertiesForKeys: nil)) ?? []
        return files.first { $0.deletingPathExtension().lastPathComponent == "whole-\(kind.rawValue)" && $0.pathExtension != "part" }
            .map { Assembled(kind: kind, file: $0, type: $0.pathExtension) }
    }

    private func file(_ kind: MediaTrack.Kind, _ index: Int) -> URL {
        request.workFolder.appendingPathComponent(Self.name(kind, index))
    }

    /// One header has to fit all parts, because only the first is kept.
    private func checkHeaders(of track: MediaTrack) throws {
        guard track.type == "mp4", assembled(track.kind) == nil else { return }
        let headers = try track.pieces.indices.filter { track.pieces[$0].isInit }
            .map { FragmentedMP4.tracks(in: try Data(contentsOf: file(track.kind, $0))) }
        guard headers.allSatisfy({ $0 == headers.first }) else { throw MediaProblem.unsupported }
    }

    private func assemble(_ track: MediaTrack) throws -> Assembled {
        if let done = assembled(track.kind) { return done }
        let type = try actualType(of: track)
        let target = request.workFolder.appendingPathComponent("whole-\(track.kind.rawValue)")
        let partial = target.appendingPathExtension("part")
        let files = track.pieces.indices.map { file(track.kind, $0) }

        try Data().write(to: partial)
        let handle = try FileHandle(forWritingTo: partial)
        defer { try? handle.close() }
        var header: [UInt32: FragmentedMP4.Track]?
        var origin: Double?
        var section = 0
        var shift = 0.0
        for (piece, file) in zip(track.pieces, files) {
            try Task.checkCancellation()
            var data = try Data(contentsOf: file, options: .mappedIfSafe)
            if ["aac", "mp3"].contains(type) { data = Self.withoutTag(data) }
            if type == "mp4", !piece.isWholeFile {
                if piece.isInit {
                    guard header == nil else { continue }
                    header = FragmentedMP4.tracks(in: data)
                } else if let header {
                    if origin == nil { origin = FragmentedMP4.firstTime(in: data, tracks: header).map { $0 - piece.start } }
                    if piece.section != section {
                        section = piece.section
                        let wanted = (origin ?? 0) + piece.start
                        shift = wanted - (FragmentedMP4.firstTime(in: data, tracks: header) ?? wanted)
                        // Timestamps that simply go on are more exact than the lengths in the playlist.
                        if abs(shift) < 0.5 { shift = 0 }
                    }
                    if shift != 0 { try FragmentedMP4.move(&data, by: shift, tracks: header) }
                }
            }
            try handle.write(contentsOf: data)
        }
        let whole = target.appendingPathExtension(type)
        try FileManager.default.moveItem(at: partial, to: whole)
        for file in files { try? FileManager.default.removeItem(at: file) }
        return Assembled(kind: track.kind, file: whole, type: type)
    }

    /// Playlists do not say whether their pieces are transport streams or plain sound, and file names can be misleading.
    private func actualType(of track: MediaTrack) throws -> String {
        guard ["ts", "aac"].contains(track.type) else { return track.type }
        let start = [UInt8](try Data(contentsOf: file(track.kind, 0), options: .mappedIfSafe).prefix(3))
        if start.first == 0x47 { return "ts" }
        // An ID3 tag, or the sync pattern of ADTS.
        let isSound = start == Array("ID3".utf8) || (start.count == 3 && start[0] == 0xFF && start[1] & 0xF6 == 0xF0)
        return isSound ? "aac" : track.type
    }

    /// Each plain sound piece starts with an ID3 tag, which would be noise in the middle of a file.
    private static func withoutTag(_ data: Data) -> Data {
        let head = [UInt8](data.prefix(10))
        guard head.count == 10, head.starts(with: Array("ID3".utf8)) else { return data }
        return data.dropFirst(10 + head[6...9].reduce(0) { $0 << 7 | Int($1 & 0x7F) })
    }

    /// Joins, or keeps the single file as it is when nobody can turn it into the wanted kind.
    private func finish(_ files: [Assembled]) async throws -> URL {
        let wanted = request.plan.container
        let types = files.map(\.type)
        let isSeparate = files.count > 1
        let isFile = if case .file = request.plan.source { true } else { false }

        // A single MP4 or WebM stream is joined too: that turns its fragments into an ordinary file that knows its length.
        if !isFile, isSeparate || ["mp4", "webm"].contains(types[0]) || types[0] != wanted {
            var problem: (any Error)?
            for joiner in await joining.able(types, container: wanted) {
                let output = freeOutput(wanted)
                do {
                    let video = files.first { $0.kind == .video }, audio = files.first { $0.kind == .audio }
                    try await joiner.join(video: video?.file, audio: audio?.file, output: output)
                    try? FileManager.default.removeItem(at: request.workFolder)
                    return output
                } catch {
                    try Task.checkCancellation()
                    problem = error
                }
            }
            if isSeparate {
                guard let problem else { throw Self.needsFFmpeg }
                throw problem as? DownloadFailure ?? .joiningFailed(problem.localizedDescription)
            }
        }
        // MP4 fragments in one file already are a valid MP4.
        let output = freeOutput(isFile || types[0] == "mp4" ? wanted : types[0])
        try FileManager.default.moveItem(at: files[0].file, to: output)
        try? FileManager.default.removeItem(at: request.workFolder)
        return output
    }

    /// `request.output` with the right extension, and a number when that name is taken.
    private func freeOutput(_ type: String) -> URL {
        let known = ["mp4", "m4v", "mov", "mkv", "m4a", "webm", "ts", "aac", "mp3", "wav", "flac", "ogg"]
        let hasType = known.contains(request.output.pathExtension.lowercased())
        let base = hasType ? request.output.deletingPathExtension() : request.output
        let name = base.lastPathComponent
        let folder = base.deletingLastPathComponent()
        var output = folder.appendingPathComponent("\(name).\(type)")
        var number = 2
        while FileManager.default.fileExists(atPath: output.path) {
            output = folder.appendingPathComponent("\(name) (\(number)).\(type)")
            number += 1
        }
        return output
    }

    // MARK: Disk

    private var freeSpace: Int64 {
        let values = try? FileManager.default.attributesOfFileSystem(forPath: request.workFolder.path)
        return (values?[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
    }

    private static func isDiskFull(_ error: any Error) -> Bool {
        if (error as? CocoaError)?.code == .fileWriteOutOfSpace || (error as? POSIXError)?.code == .ENOSPC { return true }
        return ((error as NSError).userInfo[NSUnderlyingErrorKey] as? any Error).map(isDiskFull) ?? false
    }
}
