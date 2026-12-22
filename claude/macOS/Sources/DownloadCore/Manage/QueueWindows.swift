import Foundation

/// The time between a scheduled start and stop. Without a stop time it stays open until the next start.
struct QueueWindow: Hashable, Sendable {
    var start: Date
    var end: Date?
    func contains(_ date: Date) -> Bool { date >= start && end.map { date < $0 } ?? true }
}

/// Works with calendar days, so a day with 23 or 25 hours is no different.
extension QueueSchedule {
    /// The latest window that has begun.
    func latestWindow(at date: Date, calendar: Calendar) -> QueueWindow? {
        windows(around: date, days: -8...0, calendar: calendar).last { $0.start <= date }
    }

    func nextStart(after date: Date, calendar: Calendar) -> Date? {
        windows(around: date, days: 0...8, calendar: calendar).first { $0.start > date }?.start
    }

    /// Whether a stop time passed after `date`, up to and including `now`.
    func stops(after date: Date, upTo now: Date, calendar: Calendar) -> Bool {
        guard let stopsAt else { return false }
        let stops = startsAt == nil
            ? days(around: now, -8...0, calendar: calendar).compactMap { time(stopsAt, on: $0, calendar: calendar) }
            : windows(around: now, days: -9...0, calendar: calendar).compactMap(\.end)
        return stops.contains { $0 > date && $0 <= now }
    }

    private func windows(around date: Date, days range: ClosedRange<Int>, calendar: Calendar) -> [QueueWindow] {
        guard let startsAt else { return [] }
        return days(around: date, range, calendar: calendar).compactMap { day in
            guard let start = time(startsAt, on: day, calendar: calendar) else { return nil }
            guard let stopsAt else { return QueueWindow(start: start) }
            let lastDay = stopsAt > startsAt ? day : calendar.date(byAdding: .day, value: 1, to: day) ?? day
            return QueueWindow(start: start, end: time(stopsAt, on: lastDay, calendar: calendar))
        }
    }

    /// The chosen weekdays, counted from today.
    private func days(around date: Date, _ range: ClosedRange<Int>, calendar: Calendar) -> [Date] {
        range.compactMap { calendar.date(byAdding: .day, value: $0, to: calendar.startOfDay(for: date)) }
            .filter { days.contains(calendar.component(.weekday, from: $0)) }
    }

    private func time(_ time: ClockTime, on day: Date, calendar: Calendar) -> Date? {
        calendar.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: day)
    }
}

extension SpeedLimits {
    /// Also works for hours over midnight. The same time twice means the whole day.
    func applies(at date: Date, calendar: Calendar) -> Bool {
        guard onlyBetween, from != until else { return true }
        let time = ClockTime(calendar.component(.hour, from: date), calendar.component(.minute, from: date))
        return from < until ? time >= from && time < until : time >= from || time < until
    }
}
