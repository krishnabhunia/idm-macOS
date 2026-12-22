import Foundation
import Testing
@testable import DownloadCore

/// Time that only moves when a test says so.
///
/// `@unchecked Sendable`: the state is guarded by `lock`.
private final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time = Duration.zero
    private var sleeper: CheckedContinuation<Void, Never>?
    private var isStopped = false

    var now: Duration { lock.withLock { time } }

    func sleep(_: Duration) async {
        await withCheckedContinuation { continuation in
            lock.withLock {
                if isStopped { continuation.resume() } else { sleeper = continuation }
            }
        }
    }

    /// Lets the limiter end what it is doing.
    func stop() {
        lock.withLock {
            isStopped = true
            sleeper?.resume()
            sleeper = nil
        }
    }

    /// Ends the current sleep of the limiter after `duration`.
    func advance(by duration: Duration) async {
        while !Task.isCancelled {
            let current = lock.withLock {
                defer { sleeper = nil }
                if sleeper != nil { time += duration }
                return sleeper
            }
            if let current { return current.resume() }
            await Task.yield()
        }
    }

    /// Moves the time without waking anyone.
    func skip(_ duration: Duration) { lock.withLock { time += duration } }
}

private actor Counter {
    private(set) var bytes: [UUID: Int] = [:]
    func add(_ count: Int, _ id: UUID) { bytes[id, default: 0] += count }
}

@Suite(.timeLimit(.minutes(1))) struct SpeedLimiterTests {
    private let clock = ManualClock()
    private let limiter: SpeedLimiter
    private let a = UUID()
    private let b = UUID()

    init() {
        let clock = clock
        limiter = SpeedLimiter(now: { clock.now }, sleep: { await clock.sleep($0) })
    }

    private func waitUntil(waiting count: Int) async {
        while await limiter.waitingCount != count, !Task.isCancelled { await Task.yield() }
    }

    /// Runs connections that always want more, for `ticks` times 50 ms, and returns what each download got.
    private func transfer(_ connections: [UUID: Int], ticks: Int, piece: Int = 1000) async -> [UUID: Int] {
        let counter = Counter()
        let total = connections.values.reduce(0, +)
        await withTaskGroup(of: Void.self) { group in
            for (id, count) in connections {
                for _ in 0..<count {
                    group.addTask {
                        while (try? await limiter.acquire(piece, for: id)) != nil { await counter.add(piece, id) }
                    }
                }
            }
            for _ in 0..<ticks {
                await waitUntil(waiting: total)
                await clock.advance(by: .milliseconds(50))
            }
            await waitUntil(waiting: total)
            group.cancelAll()
            clock.stop()
        }
        return await counter.bytes
    }

    @Test func withoutLimitsNothingWaits() async throws {
        try await limiter.acquire(1_000_000_000, for: a)
        await limiter.setLimit(10, for: b)
        try await limiter.acquire(1_000_000_000, for: a)
        #expect(clock.now == .zero)
    }

    @Test func holdsTheTotal() async {
        await limiter.setTotal(1_000_000)
        let bytes = await transfer([a: 3], ticks: 40)
        #expect((1_900_000...2_000_000).contains(bytes[a]!))
    }

    @Test func sharesEquallyWhateverTheNumberOfConnections() async {
        await limiter.setTotal(1_000_000)
        let bytes = await transfer([a: 8, b: 1], ticks: 40)
        #expect((900_000...1_000_000).contains(bytes[a]!))
        #expect((900_000...1_000_000).contains(bytes[b]!))
    }

    @Test func ownLimitAppliesAndTheRestGoesToOthers() async {
        await limiter.setTotal(1_000_000)
        await limiter.setLimit(100_000, for: a)
        let bytes = await transfer([a: 4, b: 2], ticks: 80)
        #expect((380_000...400_000).contains(bytes[a]!))
        // Before its account is full, the slow download holds back a little of the total.
        #expect((3_400_000...3_600_000).contains(bytes[b]!))
    }

    @Test func savesUpNoLongBurst() async throws {
        await limiter.setTotal(1_000_000)
        async let first: Void = limiter.acquire(1, for: a)
        await waitUntil(waiting: 1)
        await clock.advance(by: .milliseconds(50))
        try await first
        clock.skip(.milliseconds(900))
        // At most a quarter of a second's worth is there at once.
        async let second: Void = limiter.acquire(250_001, for: a)
        await waitUntil(waiting: 1)
        await clock.advance(by: .milliseconds(100))
        try await second
    }

    @Test func newLimitsWorkWhileWaiting() async throws {
        await limiter.setTotal(1)
        async let waiting: Void = limiter.acquire(1_000_000, for: a)
        await waitUntil(waiting: 1)
        await limiter.setTotal(nil)
        try await waiting
        #expect(clock.now == .zero)

        await limiter.setLimit(1, for: a)
        async let again: Void = limiter.acquire(1_000, for: a)
        await waitUntil(waiting: 1)
        await limiter.setLimit(20_000, for: a)
        await clock.advance(by: .milliseconds(50))
        try await again
    }

    @Test func cancellingEndsTheWait() async {
        await limiter.setTotal(1)
        let limiter = limiter, a = a
        let task = Task { try await limiter.acquire(1_000, for: a) }
        await waitUntil(waiting: 1)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await limiter.waitingCount == 0)
    }
}
