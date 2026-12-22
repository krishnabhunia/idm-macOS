import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One token bucket per file. A change of limit or a cancellation wakes any
/// blocked writers, including those waiting at a very low speed.
final class TransferControl: @unchecked Sendable {
    private let condition = NSCondition()
    private var started = false
    private var cancelled = false
    private var active: [ObjectIdentifier: URLSessionDataTask] = [:]
    private var limit: Double?
    private var tokens: Double = 0
    private var lastRefill = ProcessInfo.processInfo.systemUptime

    func begin() throws {
        condition.lock()
        defer { condition.unlock() }
        if cancelled { throw CancellationError() }
        if started { throw TransferError.alreadyRunning }
        started = true
    }

    func check() throws {
        condition.lock()
        defer { condition.unlock() }
        if cancelled { throw CancellationError() }
    }

    func register(_ task: URLSessionDataTask) throws {
        condition.lock()
        defer { condition.unlock() }
        if cancelled { throw CancellationError() }
        active[ObjectIdentifier(task)] = task
    }

    func unregister(_ task: URLSessionDataTask) {
        condition.lock()
        active.removeValue(forKey: ObjectIdentifier(task))
        condition.unlock()
    }

    func cancel() {
        condition.lock()
        cancelled = true
        let tasks = Array(active.values)
        condition.broadcast()
        condition.unlock()
        for task in tasks { task.cancel() }
    }

    func setLimit(_ value: Int64?) {
        condition.lock()
        limit = value.flatMap { $0 > 0 ? Double($0) : nil }
        tokens = 0
        lastRefill = ProcessInfo.processInfo.systemUptime
        condition.broadcast()
        condition.unlock()
    }

    var limited: Bool {
        condition.lock()
        defer { condition.unlock() }
        return limit != nil
    }

    func allowance(_ requested: Int) throws -> Int {
        condition.lock()
        defer { condition.unlock() }
        while true {
            if cancelled { throw CancellationError() }
            guard let limit else { return requested }
            let now = ProcessInfo.processInfo.systemUptime
            let batch = min(Double(requested), max(1, floor(limit / 30)))
            tokens = min(max(1, limit / 10), tokens + (now - lastRefill) * limit)
            lastRefill = now
            if tokens >= batch {
                tokens -= batch
                return Int(batch)
            }
            _ = condition.wait(until: Date(timeIntervalSinceNow: min(0.1, (batch - tokens) / limit)))
        }
    }
}

final class ProgressMeter: @unchecked Sendable {
    private struct Sample {
        let offset: Int64
        let length: Int64?
        var bytes: Int64
        var lastBytes: Int64
        var rate: Double = 0
        var state: String
    }

    private let lock = NSLock()
    private let report: @Sendable (TransferProgress) -> Void
    private var samples: [Sample] = []
    private var total: Int64?
    private var resumable = false
    private var lastUpdate = ProcessInfo.processInfo.systemUptime

    init(_ report: @escaping @Sendable (TransferProgress) -> Void) { self.report = report }

    func start(_ plan: Plan, parts: [Part]) {
        total = plan.length
        resumable = plan.validator != nil
        samples = parts.map {
            Sample(offset: $0.offset, length: $0.length, bytes: $0.written, lastBytes: $0.written,
                   state: $0.isComplete ? "Finished" : "Connecting")
        }
        emit(force: true)
    }

    func record(_ part: Part, complete: Bool = false) {
        lock.lock()
        defer { lock.unlock() }
        samples[part.index].bytes = part.written
        samples[part.index].state = complete ? "Finished" : "Downloading"
        emit(force: complete)
    }

    // Called after all workers have returned. Flush even a short final
    // interval so the paused row matches exactly what is on disk.
    func stop(completed: Bool) {
        guard !samples.isEmpty else { return }
        if completed {
            total = samples.reduce(0) { $0 + $1.bytes }
        } else {
            for i in samples.indices where samples[i].state != "Finished" {
                samples[i].state = "Stopped"
                samples[i].rate = 0
                samples[i].lastBytes = samples[i].bytes
            }
        }
        emit(force: true)
    }

    private func emit(force: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        let interval = now - lastUpdate
        guard interval >= 0.15 || force else { return }
        var result: [ConnectionProgress] = []
        for i in samples.indices {
            if interval >= 0.15 {
                samples[i].rate = Double(samples[i].bytes - samples[i].lastBytes) / interval
                samples[i].lastBytes = samples[i].bytes
            }
            let sample = samples[i]
            let done = sample.state == "Finished"
            result.append(ConnectionProgress(
                id: i + 1, offset: sample.offset, downloaded: sample.bytes,
                total: sample.length ?? (done ? sample.bytes : nil),
                bytesPerSecond: done ? 0 : sample.rate, state: sample.state
            ))
        }
        if interval >= 0.15 { lastUpdate = now }
        report(TransferProgress(downloaded: result.reduce(0) { $0 + $1.downloaded },
                                total: total, bytesPerSecond: result.reduce(0) { $0 + $1.bytesPerSecond },
                                resumable: resumable, connections: result))
    }
}
