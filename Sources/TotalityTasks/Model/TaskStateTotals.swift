import Foundation

enum TaskStateTotals {
    /// Counts open tasks in Upcoming over the next seven days, once per task even if it has both a plan and a deadline.
    nonisolated static func upcomingWeek(from tasks: [TaskItem], today: TaskDay, in calendar: Calendar) -> Int {
        let days = TaskRules.upcoming(from: tasks, events: [], today: today, in: calendar)
            .prefix(TaskRules.alwaysShownDays)
        return Set(days.flatMap { ($0.tasks + $0.deadlines).map(\.id) }).count
    }

    nonisolated static func doneToday(from tasks: [TaskItem], today: TaskDay, in calendar: Calendar) -> Int {
        tasks.filter { task in
            task.completedAt.map { TaskDay($0, in: calendar) } == today
        }.count
    }
}
