import Foundation

/// The canvas's "Done this week" tile: tasks finished on each of the last seven days, today last
/// (glass canvas, 2026-12-02).
extension TasksModel {
    public var doneByDay: [Int] {
        Self.doneByDay(tasks, endingOn: now, in: calendar)
    }

    /// Tasks done in the last seven days, and that plus what's still left for today.
    public var weekTally: (done: Int, of: Int) {
        let done = doneByDay.reduce(0, +)
        return (done, done + count(.today))
    }

    nonisolated static func doneByDay(_ tasks: [TaskItem], endingOn now: Date, in calendar: Calendar, days: Int = 7) -> [Int] {
        let today = calendar.startOfDay(for: now)
        var counts = Array(repeating: 0, count: days)
        for task in tasks {
            guard let at = task.completedAt else { continue }
            let back = calendar.dateComponents([.day], from: calendar.startOfDay(for: at), to: today).day ?? days
            if back >= 0, back < days { counts[days - 1 - back] += 1 }
        }
        return counts
    }
}
