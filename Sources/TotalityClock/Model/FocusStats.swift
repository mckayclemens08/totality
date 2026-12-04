import Foundation

struct FocusStats: Equatable {
    static let weeklyGoalMinutes = 10 * 60

    let todayMinutes: Int
    let streakDays: Int
    let weeklyPercent: Int

    nonisolated static func calculate(completedAt: [Date], now: Date, calendar: Calendar) -> Self {
        let today = calendar.startOfDay(for: now)
        let weekStart = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? today
        var sessionsToday = 0
        var sessionsThisWeek = 0
        var activeDays = Set<Date>()

        for completion in completedAt where completion <= now {
            let day = calendar.startOfDay(for: completion)
            activeDays.insert(day)
            if day == today { sessionsToday += 1 }
            if completion >= weekStart { sessionsThisWeek += 1 }
        }

        // Today still counts toward the streak before its first session, so start from yesterday then.
        var streak = 0
        var day = activeDays.contains(today) ? today : calendar.date(byAdding: .day, value: -1, to: today).map(calendar.startOfDay) ?? today
        while activeDays.contains(day) {
            streak += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = calendar.startOfDay(for: previous)
        }

        return Self(
            todayMinutes: sessionsToday * FocusSession.focusMinutes,
            streakDays: streak,
            weeklyPercent: min(100, sessionsThisWeek * FocusSession.focusMinutes * 100 / weeklyGoalMinutes)
        )
    }
}
