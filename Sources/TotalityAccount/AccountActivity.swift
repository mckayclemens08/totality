import Foundation
import Observation

/// Activity accumulated on this device for the currently signed-in account.
@MainActor
@Observable
public final class AccountActivity {
    public struct Context: Equatable {
        let username: String?
        public let reading: Bool
        public let listening: Bool

        public init(username: String?, reading: Bool, listening: Bool) {
            self.username = username
            self.reading = reading
            self.listening = listening
        }
    }

    struct Day: Codable, Equatable {
        var reading = 0.0
        var listening = 0.0
    }

    private(set) var days: [String: Day] = [:]
    @ObservationIgnored private var context: Context?
    @ObservationIgnored private var checkpoint = ContinuousClock.now
    @ObservationIgnored private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func update(_ next: Context, at now: ContinuousClock.Instant = .now, date: Date = .now) {
        if let context, let username = context.username, context.reading || context.listening {
            let elapsed = checkpoint.duration(to: now).components
            let seconds = max(0, Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18)
            if seconds > 0 {
                record(seconds: seconds, ending: date, context: context)
                if let data = try? JSONEncoder().encode(days) {
                    defaults.set(data, forKey: key(username))
                }
            }
        }

        if context?.username != next.username {
            let data = next.username.flatMap { defaults.data(forKey: key($0)) }
            days = data.flatMap { try? JSONDecoder().decode([String: Day].self, from: $0) } ?? [:]
        }
        context = next
        checkpoint = now
    }

    private func record(seconds: Double, ending date: Date, context: Context) {
        let calendar = Calendar.current
        let retention = calendar.date(byAdding: .year, value: -1, to: date) ?? date
        let first = calendar.startOfDay(for: retention)
        let cutoff = Self.dayKey(first, calendar: calendar)
        days = days.filter { $0.key >= cutoff }

        var cursor = max(first, date.addingTimeInterval(-seconds))
        while cursor < date, let interval = calendar.dateInterval(of: .day, for: cursor), interval.end > cursor {
            let end = min(interval.end, date)
            let amount = end.timeIntervalSince(cursor)
            let key = Self.dayKey(interval.start, calendar: calendar)
            if context.reading { days[key, default: Day()].reading += amount }
            if context.listening { days[key, default: Day()].listening += amount }
            cursor = end
        }
    }

    static func dayKey(_ date: Date, calendar: Calendar) -> String {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let parts = gregorian.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private func key(_ username: String) -> String { "account.activity.days.\(username)" }
}
