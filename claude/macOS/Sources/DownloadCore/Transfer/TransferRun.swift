import Foundation

/// One run of one download: several connections that fill the segments of one file.
///
/// All bookkeeping and all writing happens on this actor, so a checkpoint never counts a byte that is not written yet.
actor TransferRun {
    /// The body a connection is reading.
    private struct Stream {
        /// Offset in the file of the next byte.
        var position: Int64
        /// Offset of the last byte the server promised. Nil when it did not say.
        var end: Int64?
        /// Received but not written yet.
        var rest = Data()
    }

    private struct Slot {
        /// Index of the segment it fetches. Nil after another connection took it over.
        var segment: Int?
        var phase = ConnectionProgress.Phase.connecting
        /// New bytes this connection wrote during this run.
        var fetched: Int64 = 0
        var failures = 0
        /// `fetched` at the last failure.
        var fetchedBefore: Int64 = 0
    }

    private struct Sample {
        var time: ContinuousClock.Instant
        var total: Int64
        var slots: [Int: Int64]
    }

    private static let speedWindow = Duration.seconds(3)

    private let request: TransferRequest
    private let limiter: any SpeedLimiting
    private let tuning: HTTPTransfer.Tuning
    private let onEvent: @Sendable (TransferEvent) -> Void

    private var checkpoint: TransferCheckpoint
    private var file: PartFile?
    /// Where to ask next: the address after redirects, until it stops working.
    private var address: URL
    private var isConnected = false
    private var hasLostData = false
    private var avoidsRanges = false
    /// Connections that have been used, by number.
    private var slots: [Int: Slot] = [:]
    /// Connections that have not given up and still look for work.
    private var working: Set<Int> = [0]
    private var samples: [Sample] = []

    init(_ request: TransferRequest, limiter: any SpeedLimiting, tuning: HTTPTransfer.Tuning,
         onEvent: @escaping @Sendable (TransferEvent) -> Void) {
        self.request = request
        self.limiter = limiter
        self.tuning = tuning
        self.onEvent = onEvent
        address = request.url
        checkpoint = Self.usable(request.checkpoint, partFile: request.partFile)
            ?? TransferCheckpoint(finalURL: request.url, totalBytes: nil, acceptsRanges: false, segments: [Segment(index: 1, start: 0, end: nil)])
    }

    func run() async throws -> TransferCheckpoint {
        do {
            if !checkpoint.isComplete { try await fetch() }
            try finish()
            onEvent(.progress(progress()))
            try sendCheckpoint()
            return checkpoint
        } catch {
            if isConnected || checkpoint.receivedBytes > 0 { try? sendCheckpoint() }
            if Task.isCancelled { throw CancellationError() }
            throw HTTPSupport.failure(error)
        }
    }

    /// When the disk fails, no more are sent: the one before still counts only what is really there.
    private func sendCheckpoint() throws {
        guard !hasLostData else { return }
        do {
            if let file { try tuning.sync(file) }
        } catch {
            // The system reports such an error only once.
            hasLostData = true
            throw error
        }
        onEvent(.checkpoint(checkpoint))
    }

    /// The stored checkpoint, when it has something to keep and the bytes it counts are really there.
    private static func usable(_ stored: TransferCheckpoint?, partFile: URL) -> TransferCheckpoint? {
        guard var stored, stored.receivedBytes > 0 || stored.isComplete else { return nil }
        stored.segments.sort { $0.start < $1.start }
        var next: Int64 = 0
        var written: Int64 = 0
        for segment in stored.segments {
            guard segment.start == next, segment.received >= 0, segment.received <= segment.length ?? .max else { return nil }
            if segment.received > 0 { written = segment.start + segment.received }
            next = segment.end.map { $0 + 1 } ?? .max
        }
        guard next == stored.totalBytes ?? .max, let length = PartFile.length(of: partFile), length >= written else { return nil }
        return stored
    }

    private func finish() throws {
        let total = checkpoint.receivedBytes
        guard checkpoint.isComplete, checkpoint.totalBytes == total else { throw DownloadFailure.noConnection }
        guard PartFile.length(of: request.partFile) == total else {
            throw DownloadFailure.cannotWrite("The unfinished file was moved or changed.")
        }
    }

    // MARK: Connections

    private func fetch() async throws {
        let first = HTTPConnection(request)
        defer { first.invalidate() }
        guard let segment = checkpoint.segments.first(where: { !$0.isComplete }) else { return }
        slots[0] = Slot(segment: segment.index)
        var opened: Stream?
        while opened == nil {
            do {
                opened = try await open(0, on: first)
            } catch {
                first.close()
                _ = try await recover(0, from: error)
            }
        }
        let stream = opened

        var count = 1
        if checkpoint.acceptsRanges, let total = checkpoint.totalBytes {
            count = Int(max(1, min(Int64(request.connections), (total - checkpoint.receivedBytes) / tuning.smallestSegment)))
        }
        if checkpoint.receivedBytes == 0 { divide(by: count) }
        working = Set(0..<count)
        try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask { try await self.report(); return false }
            group.addTask { try await self.work(0, on: first, reading: stream); return true }
            for slot in 1..<count {
                group.addTask {
                    let connection = HTTPConnection(self.request)
                    defer { connection.invalidate() }
                    try await self.work(slot, on: connection)
                    return true
                }
            }
            var running = count
            while running > 0, let isConnection = try await group.next() {
                if isConnection { running -= 1 }
            }
            group.cancelAll()
        }
    }

    /// Fills one segment after another until there is nothing left to do.
    private func work(_ slot: Int, on connection: HTTPConnection, reading first: Stream? = nil) async throws {
        var stream = first
        defer { working.remove(slot) }
        while claim(slot, near: stream) {
            do {
                if let open = stream, !continues(open, with: segment(of: slot)) {
                    connection.close()
                    stream = nil
                }
                if stream == nil { stream = try await open(slot, on: connection) }
                if let open = stream { stream = try await receive(open, for: slot, on: connection) }
            } catch {
                stream = nil
                connection.close()
                guard try await recover(slot, from: error) else { return }
            }
        }
        if slots[slot]?.fetched == 0 { slots[slot] = nil }
        slots[slot]?.phase = .done
    }

    /// Reads until the slot's segment is full or the body ends. Returns the body when it has more to give.
    private func receive(_ opened: Stream, for slot: Int, on connection: HTTPConnection) async throws -> Stream? {
        var stream = opened
        var piece = 16 * 1024
        while !segment(of: slot).isComplete {
            if stream.rest.isEmpty {
                guard let data = try await connection.read() else {
                    try endOfBody(at: stream.position, promised: stream.end)
                    return nil
                }
                stream.rest = data
            }
            let part = stream.rest.prefix(piece)
            let start = ContinuousClock.now
            try await limiter.acquire(part.count, for: request.id)
            // Small pieces keep a slow limit smooth, large ones keep a fast transfer cheap.
            piece = ContinuousClock.now - start > .milliseconds(100) ? max(1024, piece / 2) : min(64 * 1024, piece * 2)
            let used = try store(part, at: stream.position, for: slot)
            stream.rest = stream.rest.dropFirst(used)
            stream.position += Int64(used)
        }
        return stream
    }

    /// Decides what happens after an error. Returns true to try again, false when the other connections go on without this one.
    private func recover(_ slot: Int, from error: any Error) async throws -> Bool {
        try Task.checkCancellation()
        let failure = HTTPSupport.failure(error)
        switch failure {
        case .diskFull, .cannotWrite: throw failure
        case .fileChanged(let size?) where size != checkpoint.totalBytes: throw failure
        // Without ranges, an ETag or a date, nobody can tell whether it is the same file. What is here cannot be continued,
        // but the download can start again from zero like after any lost connection.
        case .fileChanged(nil) where isConnected && !checkpoint.acceptsRanges: throw DownloadFailure.noConnection
        default: break
        }
        guard var state = slots[slot] else { return false }
        if state.fetched > state.fetchedBefore {
            state.failures = 0
            state.fetchedBefore = state.fetched
        }
        let hasOthers = working.count > 1
        var isRefused = false
        if hasOthers, state.fetched == 0 {
            // The server lets fewer connections in than asked for.
            isRefused = [.forbidden, .serverError(status: 429), .serverError(status: 503)].contains(failure)
        }
        // A server that counts connections may say "forbidden" until it has noticed that the last one ended.
        let mayPass = failure.isTemporary || (failure == .forbidden && isConnected)
        guard !isRefused, mayPass, state.failures < tuning.tries else {
            guard hasOthers else { throw failure }
            working.remove(slot)
            slots[slot] = nil
            return false
        }
        state.failures += 1
        state.phase = .waiting
        slots[slot] = state
        try await Task.sleep(for: tuning.firstWait * (1 << (state.failures - 1)))
        slots[slot]?.phase = .connecting
        return true
    }

    // MARK: Requests

    /// Asks for the rest of the slot's segment. Returns nil when another connection took the segment over in the meantime.
    private func open(_ slot: Int, on connection: HTTPConnection) async throws -> Stream? {
        slots[slot]?.phase = .connecting
        while true {
            let segment = segment(of: slot)
            let position = segment.start + segment.received
            let url = address
            var headers: [String: String] = [:]
            if !avoidsRanges {
                headers["Range"] = "bytes=\(position)-\(segment.end.map(String.init) ?? "")"
                headers["If-Range"] = checkpoint.validator.ifRangeValue
            }
            let reply = try await connection.open(url, request, headers: headers)
            guard slots[slot]?.segment == segment.index else {
                // A refusal still counts.
                try reply.check()
                return nil
            }
            if [401, 403, 404, 410].contains(reply.status), url != request.url {
                // The address after the redirect may have expired. The first one leads to a new one.
                if address == url { address = request.url }
                continue
            }
            if !isConnected, checkpoint.receivedBytes == 0, !avoidsRanges, !reply.isEmptyFile,
               reply.mayDislikeRanges || (reply.status == 206 && !reply.isPart(from: 0)) {
                avoidsRanges = true
                continue
            }
            return try accept(reply, for: slot, at: position)
        }
    }

    private func accept(_ reply: HTTPReply, for slot: Int, at position: Int64) throws -> Stream {
        let hasNothing = checkpoint.receivedBytes == 0 && working.count == 1
        if reply.status == 416, let total = reply.range?.total, total > 0 { try checkIsSameFile(size: total, reply.validator) }
        try reply.check()
        try reply.checkIsNotPage(insteadOf: request.url)

        let stream: Stream
        if reply.status == 206 {
            guard reply.isPart(from: position), let range = reply.range else {
                throw DownloadFailure.unexpectedReply("The server sent another part of the file than asked for.")
            }
            try checkIsSameFile(size: range.total, reply.validator)
            // The end of this part could be taken for the end of the file.
            guard range.total ?? checkpoint.totalBytes != nil else { throw DownloadFailure.fileChanged(newSize: nil) }
            stream = Stream(position: position, end: range.end)
            if !isConnected {
                checkpoint.acceptsRanges = true
                if checkpoint.totalBytes == nil, let total = range.total { setTotal(total) }
            }
        } else if hasNothing {
            // The whole file in one stream.
            let total = reply.probe.totalBytes
            checkpoint.validator = reply.validator
            checkpoint.acceptsRanges = false
            checkpoint.totalBytes = total
            checkpoint.segments = [Segment(index: 1, start: 0, end: total.map { $0 - 1 })]
            slots[slot]?.segment = 1
            try file?.setLength(total ?? 0)
            stream = Stream(position: 0, end: total.map { $0 - 1 })
        } else {
            try checkIsSameFile(size: reply.length, reply.validator)
            // Without ranges, a lost connection can only be continued by reading the first part again and skipping it.
            guard isConnected, !checkpoint.acceptsRanges, reply.validator.ifRangeValue != nil, reply.validator == checkpoint.validator else {
                throw DownloadFailure.fileChanged(newSize: nil)
            }
            stream = Stream(position: 0, end: reply.length.map { $0 - 1 })
        }
        address = reply.url
        slots[slot]?.phase = .receiving
        if !isConnected { try connected(reply) }
        return stream
    }

    private func connected(_ reply: HTTPReply) throws {
        if checkpoint.receivedBytes == 0 || checkpoint.validator == ResourceValidator() { checkpoint.validator = reply.validator }
        checkpoint.finalURL = reply.url
        var result = reply.probe
        result.totalBytes = checkpoint.totalBytes
        result.acceptsRanges = checkpoint.acceptsRanges
        isConnected = true
        onEvent(.connected(result))

        // First, because it makes the folder whose free space is asked for.
        let file = try PartFile(request.partFile)
        if let total = checkpoint.totalBytes {
            let needed = total - checkpoint.receivedBytes
            if let available = tuning.freeSpace(request.partFile.deletingLastPathComponent()), available < needed {
                throw DownloadFailure.diskFull(needed: needed, available: available)
            }
        }
        if checkpoint.receivedBytes == 0 { try file.setLength(0) }
        if let total = checkpoint.totalBytes { try file.setLength(total) }
        self.file = file
        samples = [sample()]
    }

    /// Only says no when it is clear.
    private func checkIsSameFile(size: Int64?, _ validator: ResourceValidator) throws {
        guard checkpoint.receivedBytes > 0 || isConnected else { return }
        let old = checkpoint.validator
        var isOther = false
        if let size, let total = checkpoint.totalBytes, size != total {
            isOther = true
        } else if let before = old.etag, let now = validator.etag, Self.withoutWeakMark(before) != Self.withoutWeakMark(now) {
            // Equal weak ETags prove nothing, but different ones show a change.
            isOther = true
        } else if !(old.hasStrongETag && validator.hasStrongETag), let before = old.lastModified, let now = validator.lastModified {
            isOther = before != now
        }
        if isOther { throw DownloadFailure.fileChanged(newSize: size) }
    }

    private static func withoutWeakMark(_ etag: String) -> Substring { etag.hasPrefix("W/") ? etag.dropFirst(2) : etag[...] }

    // MARK: Segments

    private func segment(of slot: Int) -> Segment { checkpoint.segments[position(of: slot)] }

    private func position(of slot: Int) -> Int {
        // Segments are never removed, and a slot that is receiving always has one.
        checkpoint.segments.firstIndex { $0.index == slots[slot]?.segment }!
    }

    private func setTotal(_ total: Int64) {
        checkpoint.totalBytes = total
        checkpoint.segments[checkpoint.segments.count - 1].end = total - 1
    }

    /// The end of a body is the end of the file only when the server never said how long the file is.
    private func endOfBody(at position: Int64, promised end: Int64?) throws {
        if let end {
            guard position > end else { throw DownloadFailure.noConnection }
        } else if checkpoint.totalBytes != nil || position < checkpoint.receivedBytes {
            throw DownloadFailure.noConnection
        }
        if checkpoint.totalBytes == nil { setTotal(position) }
    }

    /// Equal segments for a new file.
    private func divide(by count: Int) {
        guard count > 1, let total = checkpoint.totalBytes else { return }
        let count = Int64(count)
        checkpoint.segments = (0..<count).map {
            Segment(index: Int($0) + 1, start: total * $0 / count, end: total * ($0 + 1) / count - 1)
        }
    }

    /// Whether the body holds what the segment still needs.
    private func continues(_ stream: Stream, with segment: Segment) -> Bool {
        let next = segment.start + segment.received
        // A body that starts too early is only used when the server has no ranges.
        guard stream.position == next || (!checkpoint.acceptsRanges && stream.position < next) else { return false }
        guard let end = stream.end, let last = segment.end else { return true }
        return end >= last
    }

    /// Gives the slot a segment to work on. Returns false when there is nothing left to do.
    private func claim(_ slot: Int, near stream: Stream?) -> Bool {
        if slots[slot]?.segment != nil, !segment(of: slot).isComplete { return true }
        guard let next = nextSegment(near: stream) else { return false }
        slots[slot, default: Slot()].segment = next.index
        return true
    }

    /// Best is one that `stream` goes on with, even when another connection still waits for its first byte: some links work
    /// only once. Then one that nobody fetches, then half of the largest one.
    private func nextSegment(near stream: Stream?) -> Segment? {
        let taken = Set(slots.values.compactMap(\.segment))
        let open = checkpoint.segments.filter { !$0.isComplete }
        if let stream, let next = open.first(where: { continues(stream, with: $0) }) {
            guard let owner = slots.first(where: { $0.value.segment == next.index }) else { return next }
            if owner.value.phase != .receiving {
                slots[owner.key]?.segment = nil
                return next
            }
        }
        return open.first { !taken.contains($0.index) } ?? split()
    }

    /// Cuts the largest remaining segment in two, so that speed holds until the end.
    private func split() -> Segment? {
        guard checkpoint.acceptsRanges else { return nil }
        func left(_ segment: Segment) -> Int64 { (segment.length ?? 0) - segment.received }
        guard let index = checkpoint.segments.indices.max(by: { left(checkpoint.segments[$0]) < left(checkpoint.segments[$1]) }),
              left(checkpoint.segments[index]) >= 2 * tuning.smallestSegment else { return nil }
        let old = checkpoint.segments[index]
        let middle = old.start + old.received + left(old) / 2
        let new = Segment(index: (checkpoint.segments.map(\.index).max() ?? 0) + 1, start: middle, end: old.end)
        checkpoint.segments[index].end = middle - 1
        checkpoint.segments.insert(new, at: index + 1)
        return new
    }

    /// Writes the bytes the slot's segment still needs. Returns how many bytes of `data` are used up.
    private func store(_ data: Data, at position: Int64, for slot: Int) throws -> Int {
        let index = self.position(of: slot)
        let segment = checkpoint.segments[index]
        let next = segment.start + segment.received
        let known = Int(min(Int64(data.count), next - position))
        var new = data.dropFirst(known)
        if let end = segment.end { new = new.prefix(Int(clamping: end - next + 1)) }
        if !new.isEmpty {
            do {
                try file?.write(new, at: next)
            } catch DownloadFailure.diskFull(let needed, let available) {
                let left = checkpoint.totalBytes.map { $0 - checkpoint.receivedBytes }
                throw DownloadFailure.diskFull(needed: left ?? needed, available: available)
            }
            checkpoint.segments[index].received += Int64(new.count)
            slots[slot]?.fetched += Int64(new.count)
        }
        return known + new.count
    }

    // MARK: Progress

    private func report() async throws {
        var ticks = 0
        while !Task.isCancelled {
            onEvent(.progress(progress()))
            // The first one soon, then every five seconds: each makes the disk write everything down.
            if ticks % 20 == 3 { try sendCheckpoint() }
            ticks += 1
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    private func sample() -> Sample {
        Sample(time: .now, total: checkpoint.receivedBytes, slots: slots.mapValues(\.fetched))
    }

    private func progress() -> TransferProgress {
        let now = sample()
        // The oldest sample that is kept is just outside the window.
        while samples.count > 1, now.time - samples[1].time >= Self.speedWindow { samples.removeFirst() }
        let old = samples.first ?? now
        samples.append(now)
        let seconds = (now.time - old.time) / .seconds(1)
        func speed(_ from: Int64, _ to: Int64) -> Double { seconds > 0 ? Double(to - from) / seconds : 0 }
        let connections = slots.sorted { $0.key < $1.key }.map { number, slot in
            let segment = slot.segment.map { _ in segment(of: number) }
            return ConnectionProgress(id: number, received: segment?.received ?? 0, length: segment?.length,
                                      bytesPerSecond: slot.phase == .done ? 0 : speed(old.slots[number] ?? 0, slot.fetched), phase: slot.phase)
        }
        return TransferProgress(received: checkpoint.receivedBytes, total: checkpoint.totalBytes,
                                bytesPerSecond: speed(old.total, now.total), connections: connections)
    }
}
