import Foundation

/// Counts pieces and bytes of one run and reports them.
actor MediaProgress {
    private struct Count {
        var pieces = 0
        var done = 0
        var doneBytes: Int64 = 0
        var doneSeconds = 0.0
        var seconds = 0.0
        var knownSize: Int64?
    }

    private var plan: MediaPlan
    private var counts: [MediaTrack.Kind: Count] = [:]
    /// Bytes of pieces that are still arriving, by file name.
    private var arriving: [String: Int64] = [:]
    /// Never goes down, unlike the received bytes when a piece has to start again.
    private var transferred: Int64 = 0
    private var samples: [(time: ContinuousClock.Instant, bytes: Int64)] = []
    private let onEvent: @Sendable (MediaEvent) -> Void

    init(plan: MediaPlan, tracks: [MediaTrack], onEvent: @escaping @Sendable (MediaEvent) -> Void) {
        self.plan = plan
        self.onEvent = onEvent
        for track in tracks {
            counts[track.kind] = Count(pieces: track.pieces.count, seconds: track.duration, knownSize: track.knownSize)
        }
    }

    func received(_ bytes: Int, of name: String) {
        arriving[name, default: 0] += Int64(bytes)
        transferred += Int64(bytes)
    }

    /// What arrived of this piece cannot be used.
    func dropped(_ name: String) { arriving[name] = nil }

    func finished(_ piece: MediaPiece, _ kind: MediaTrack.Kind, name: String, bytes: Int64) {
        arriving[name] = nil
        counts[kind]?.done += 1
        counts[kind]?.doneBytes += bytes
        counts[kind]?.doneSeconds += piece.duration
    }

    /// The whole track was already put together in an earlier run.
    func finishedTrack(_ kind: MediaTrack.Kind, bytes: Int64) {
        guard let count = counts[kind] else { return }
        counts[kind]?.done = count.pieces
        counts[kind]?.doneBytes = bytes
        counts[kind]?.doneSeconds = count.seconds
    }

    var receivedBytes: Int64 { counts.values.reduce(0) { $0 + $1.doneBytes } + arriving.values.reduce(0, +) }

    /// Guessed from the pieces that are done, unless the playlist gives all lengths.
    var estimatedTotal: Int64? {
        var total: Int64 = 0
        for count in counts.values {
            if count.done == count.pieces { total += count.doneBytes; continue }
            if let known = count.knownSize { total += known; continue }
            guard count.doneSeconds > 0 else { return nil }
            guard let guess = Int64(bytes: Double(count.doneBytes) / count.doneSeconds * count.seconds) else { return nil }
            total += guess
        }
        return max(total, receivedBytes)
    }

    func report() {
        plan.videoPieces = counts[.video]?.pieces ?? 0
        plan.videoPiecesDone = counts[.video]?.done ?? 0
        plan.audioPieces = counts[.audio]?.pieces ?? 0
        plan.audioPiecesDone = counts[.audio]?.done ?? 0

        // The average over the last three seconds.
        let now = ContinuousClock.now
        samples.append((now, transferred))
        samples.removeAll { now - $0.time > .seconds(3) }
        let span = samples.first.map { (now - $0.time) / .seconds(1) } ?? 0
        let speed = span > 0 ? Double(transferred - samples[0].bytes) / span : 0
        onEvent(.progress(plan, received: receivedBytes, estimatedTotal: estimatedTotal, bytesPerSecond: speed))
    }
}
