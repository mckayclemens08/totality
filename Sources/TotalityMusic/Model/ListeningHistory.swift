import Foundation
import Observation

enum ListeningHistory {
    typealias Totals = [String: TimeInterval]

    struct Week {
        let seconds: [TimeInterval]
        let todayIndex: Int
        let total: TimeInterval
    }

    nonisolated static func dayKey(for date: Date, calendar: Calendar) -> String {
        // A civil date in the listener's time zone stays readable if they change calendar systems.
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let day = gregorian.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }

    nonisolated static func retained(_ totals: Totals, on date: Date, calendar: Calendar) -> Totals {
        let today = calendar.startOfDay(for: date)
        guard let oldest = calendar.date(byAdding: .day, value: -59, to: today) else { return totals }
        let firstKey = dayKey(for: oldest, calendar: calendar)
        let todayKey = dayKey(for: today, calendar: calendar)
        return totals.filter { firstKey <= $0.key && $0.key <= todayKey }
    }

    nonisolated static func accumulating(
        _ totals: Totals, from start: Date, to end: Date, calendar: Calendar
    ) -> Totals {
        var totals = totals
        var cursor = start
        while cursor < end, let day = calendar.dateInterval(of: .day, for: cursor), day.end > cursor {
            let segmentEnd = min(day.end, end)
            totals[dayKey(for: cursor, calendar: calendar), default: 0] += segmentEnd.timeIntervalSince(cursor)
            cursor = segmentEnd
        }
        return retained(totals, on: end, calendar: calendar)
    }

    nonisolated static func week(_ totals: Totals, containing date: Date, calendar: Calendar) -> Week {
        let today = calendar.startOfDay(for: date)
        let todayIndex = (calendar.component(.weekday, from: today) + 5) % 7
        let seconds: [TimeInterval] = (0..<7).map { index in
            guard let day = calendar.date(byAdding: .day, value: index - todayIndex, to: today) else { return 0 }
            return totals[dayKey(for: day, calendar: calendar), default: 0]
        }
        return Week(seconds: seconds, todayIndex: todayIndex, total: seconds.reduce(0, +))
    }

    nonisolated static func barFractions(for seconds: [TimeInterval]) -> [Double] {
        guard let peak = seconds.max(), peak > 0 else { return seconds.map { _ in 0 } }
        return seconds.map { $0 / peak }
    }

    nonisolated static func summary(for seconds: TimeInterval) -> String {
        guard seconds > 0 else { return "Nothing yet this week" }
        let minutes = Int(seconds / 60)
        if minutes == 0 { return "Less than 1m listened" }
        if minutes < 60 { return "\(minutes)m listened" }
        return "\(minutes / 60)h \(minutes % 60)m listened"
    }
}

/// A playhead sample uses monotonic time to bound the listening credited when the system clock changes.
struct ListeningSample {
    let position: TimeInterval
    var date = Date.now
    var instant = ContinuousClock.now

    nonisolated static func elapsed(
        from previous: Self, to current: Self, rate: Double
    ) -> TimeInterval {
        guard rate.isFinite, rate > 0 else { return 0 }
        let duration = previous.instant.duration(to: current.instant).components
        let wallTime = Double(duration.seconds) + Double(duration.attoseconds) / 1e18
        let mediaTime = (current.position - previous.position) / rate
        guard wallTime > 0, mediaTime.isFinite, mediaTime > 0,
              mediaTime <= wallTime + 0.25 else { return 0 }
        return min(wallTime, mediaTime)
    }
}

@MainActor
@Observable
final class DeviceListeningHistory {
    private static let key = "music.listeningHistory.dailySeconds"
    private let defaults: UserDefaults
    private(set) var totals: ListeningHistory.Totals

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        totals = defaults.dictionary(forKey: Self.key) as? ListeningHistory.Totals ?? [:]
        prune()
    }

    func prune() {
        save(ListeningHistory.retained(totals, on: .now, calendar: .autoupdatingCurrent))
    }

    func record(from previous: ListeningSample, to current: ListeningSample, rate: Double) {
        let seconds = ListeningSample.elapsed(from: previous, to: current, rate: rate)
        guard seconds > 0 else { return }
        save(ListeningHistory.accumulating(
            totals, from: current.date.addingTimeInterval(-seconds), to: current.date,
            calendar: .autoupdatingCurrent
        ))
    }

    private func save(_ updated: ListeningHistory.Totals) {
        guard updated != totals else { return }
        totals = updated
        defaults.set(updated, forKey: Self.key)
    }
}
