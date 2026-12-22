import AVFoundation
import DownloadCore

/// Joins MP4 picture and sound with macOS itself. Nothing is encoded again.
/// AVFoundation cannot read transport streams or WebM; those are left to FFmpeg.
struct AVFoundationJoiner: MediaJoining {
    private struct Track {
        var source: AVAssetTrack
        var type: AVMediaType
        var range: CMTimeRange
    }

    func canJoin(pieceType: String, hasSeparateAudio: Bool, container: String) async -> Bool {
        pieceType == "mp4" && ["mp4", "m4a"].contains(container)
    }

    func join(video: URL?, audio: URL?, output: URL) async throws {
        // Next to the finished file, so that putting it in place is only a change of name.
        let temporary = output.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).\(output.pathExtension)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        do {
            var files: [[Track]] = []
            // The sound inside the video file is used only when there is no separate one.
            if let video { files.append(try await tracks(in: video, audio == nil ? [.video, .audio] : [.video])) }
            if let audio { files.append(try await tracks(in: audio, [.audio])) }

            let composition = AVMutableComposition()
            for (track, start) in zip(files, starts(of: files)).flatMap({ tracks, start in tracks.map { ($0, start) } }) {
                guard let target = composition.addMutableTrack(withMediaType: track.type, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                    throw DownloadFailure.joiningFailed("macOS cannot join this video.")
                }
                try target.insertTimeRange(track.range, of: track.source, at: CMTimeSubtract(track.range.start, start))
                if track.type == .video { target.preferredTransform = try await track.source.load(.preferredTransform) }
            }

            guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
                throw DownloadFailure.joiningFailed("macOS cannot export this video.")
            }
            export.shouldOptimizeForNetworkUse = true
            try await export.export(to: temporary, as: output.pathExtension == "m4a" ? .m4a : .mp4)
            try FileManager.default.moveItem(at: temporary, to: output)
        } catch {
            try Task.checkCancellation()
            if let failure = error as? DownloadFailure { throw failure }
            throw DownloadFailure.joiningFailed(error.localizedDescription)
        }
    }

    /// The first type must be there. The others may be missing: some videos have no sound.
    private func tracks(in file: URL, _ types: [AVMediaType]) async throws -> [Track] {
        let asset = AVURLAsset(url: file, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        var result: [Track] = []
        for type in types {
            guard let source = try await asset.loadTracks(withMediaType: type).first else { continue }
            result.append(Track(source: source, type: type, range: try await source.load(.timeRange)))
        }
        guard result.first?.type == types.first else { throw DownloadFailure.joiningFailed("macOS cannot read this stream.") }
        return result
    }

    /// Streams rarely start at zero, so all times are moved back. Picture and sound keep a small distance between them;
    /// a large one means that their clocks have nothing to do with each other, and each file is moved to zero.
    private func starts(of files: [[Track]]) -> [CMTime] {
        let own = files.map { tracks in tracks.map { $0.range.start }.min() ?? .zero }
        guard let first = own.min(), let last = own.max(), CMTimeGetSeconds(CMTimeSubtract(last, first)) < 5 else { return own }
        return own.map { _ in first }
    }
}
