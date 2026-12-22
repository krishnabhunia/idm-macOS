import Foundation

/// What the limiter was told last.
struct AppliedLimits: Hashable, Sendable {
    var total: Int64?
    var each: [UUID: Int64] = [:]
}

extension DownloadManager {
    public enum LimitStatus: Hashable, Sendable {
        case off
        /// Limits apply now. `until` is set when they apply only between two times.
        case on(total: Int64?, each: Int64?, until: ClockTime?)
        /// Switched on, but outside its hours.
        case startsAt(ClockTime)
    }

    public var limitStatus: LimitStatus {
        let speed = settings.speed
        guard speed.isOn, speed.limitsTotal || speed.limitsEach else { return .off }
        guard speed.applies(at: now, calendar: dependencies.calendar) else { return .startsAt(speed.from) }
        return .on(total: speed.limitsTotal ? speed.total : nil, each: speed.limitsEach ? speed.each : nil,
                   until: speed.onlyBetween ? speed.until : nil)
    }

    /// Tells the limiter what has changed. `starting` is a transfer that is about to begin.
    func applyLimits(including starting: UUID? = nil) {
        var new = AppliedLimits()
        var each: Int64?
        if case .on(let total, let limit, _) = limitStatus { (new.total, each) = (total, limit) }
        for id in Array(runs.keys) + [starting].compactMap(\.self) {
            new.each[id] = item(id)?.speedLimit ?? each
        }
        guard new != appliedLimits else { return }
        let old = appliedLimits
        appliedLimits = new
        // One after the other, so an older limit never replaces a newer one.
        limitsTask = Task { [limiter = dependencies.limiter, previous = limitsTask, new] in
            await previous?.value
            if new.total != old.total { await limiter.setTotal(new.total) }
            for id in Set(old.each.keys).union(new.each.keys) where new.each[id] != old.each[id] {
                await limiter.setLimit(new.each[id], for: id)
            }
        }
    }
}
