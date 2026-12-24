import Foundation

/// Shares the total speed equally between the downloads that ask for it. What one of them cannot use goes to the others.
/// Within a download, connections are served in the order they asked.
public actor SpeedLimiter: SpeedLimiting {
    /// What one download may use now, in bytes.
    private struct Account {
        /// Its part of the total limit.
        var share = 0.0
        /// From its own limit.
        var own = 0.0
        var lastAsked = Duration.zero
        var waiting: [Waiter] = []
    }

    private struct Waiter {
        var number: Int
        var left: Int
        var continuation: CheckedContinuation<Void, any Error>
    }

    private static let tick = Duration.milliseconds(50)
    /// Seconds of unused speed that may be saved up.
    private static let burst = 0.2
    /// A download that asked for nothing for this long gets no share any more.
    private static let idleTime = Duration.seconds(1)

    private var total: Double?
    private var limits: [UUID: Double] = [:]
    private var accounts: [UUID: Account] = [:]
    private var lastRefill: Duration
    private var nextNumber = 0
    private var isTicking = false
    private let now: @Sendable () -> Duration
    private let sleep: @Sendable (Duration) async throws -> Void

    public init() {
        let start = ContinuousClock.now
        self.init(now: { ContinuousClock.now - start }, sleep: { try await Task.sleep(for: $0) })
    }

    init(now: @escaping @Sendable () -> Duration, sleep: @escaping @Sendable (Duration) async throws -> Void) {
        self.now = now
        self.sleep = sleep
        lastRefill = now()
    }

    /// How many `acquire` calls are waiting.
    var waitingCount: Int { accounts.values.reduce(0) { $0 + $1.waiting.count } }

    public func acquire(_ bytes: Int, for id: UUID) async throws {
        try Task.checkCancellation()
        guard bytes > 0, total != nil || limits[id] != nil else { return }
        let number = nextNumber
        nextNumber += 1
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                refill()
                accounts[id, default: Account()].waiting.append(Waiter(number: number, left: bytes, continuation: continuation))
                accounts[id]?.lastAsked = now()
                serve(id)
                startTicking()
            }
        } onCancel: {
            Task { await self.cancel(number, for: id) }
        }
    }

    public func setTotal(_ bytesPerSecond: Int64?) {
        refill()
        total = bytesPerSecond.map { Double(max(1, $0)) }
        serveAll()
    }

    public func setLimit(_ bytesPerSecond: Int64?, for id: UUID) {
        refill()
        limits[id] = bytesPerSecond.map { Double(max(1, $0)) }
        serveAll()
    }

    private func cancel(_ number: Int, for id: UUID) {
        guard let index = accounts[id]?.waiting.firstIndex(where: { $0.number == number }) else { return }
        accounts[id]?.waiting.remove(at: index).continuation.resume(throwing: CancellationError())
    }

    private func startTicking() {
        guard !isTicking, waitingCount > 0 else { return }
        isTicking = true
        Task {
            while waitingCount > 0 {
                try? await sleep(Self.tick)
                refill()
                serveAll()
            }
            isTicking = false
        }
    }

    private func refill() {
        let time = now()
        let seconds = min(Self.burst, (time - lastRefill) / .seconds(1))
        lastRefill = time
        accounts = accounts.filter { !$0.value.waiting.isEmpty || time - $0.value.lastAsked < Self.idleTime }

        for (id, limit) in limits where accounts[id] != nil {
            accounts[id]!.own = min(limit * Self.burst, accounts[id]!.own + limit * seconds)
        }
        guard let total, !accounts.isEmpty else { return }
        let most = total * Self.burst / Double(accounts.count)
        var pool = total * seconds
        var open = Array(accounts.keys)
        while pool >= 1, !open.isEmpty {
            let part = pool / Double(open.count)
            for id in open {
                let added = max(0, min(part, most - accounts[id]!.share))
                accounts[id]!.share += added
                pool -= added
            }
            open.removeAll { accounts[$0]!.share >= most }
        }
        for id in accounts.keys { accounts[id]!.share = min(most, accounts[id]!.share) }
    }

    private func serveAll() {
        for id in accounts.keys { serve(id) }
    }

    private func serve(_ id: UUID) {
        guard var account = accounts[id] else { return }
        while let waiter = account.waiting.first {
            var granted = Double(waiter.left)
            if total != nil { granted = min(granted, account.share.rounded(.down)) }
            if limits[id] != nil { granted = min(granted, account.own.rounded(.down)) }
            guard granted >= 1 else { break }
            if total != nil { account.share -= granted }
            if limits[id] != nil { account.own -= granted }
            account.waiting[0].left -= Int(granted)
            if account.waiting[0].left == 0 { account.waiting.removeFirst().continuation.resume() }
        }
        accounts[id] = account
    }
}
