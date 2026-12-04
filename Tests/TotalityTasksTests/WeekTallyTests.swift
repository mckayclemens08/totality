import Foundation
import Testing
@testable import TotalityTasks

@Suite("Done this week")
struct WeekTallyTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Denver")!
        return calendar
    }

    private func date(_ day: Int, _ hour: Int, month: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour))!
    }

    private func done(_ day: Int, _ hour: Int = 10, month: Int = 12) -> TaskItem {
        var task = TaskItem(title: "Pay electric bill", createdAt: date(1, 8, month: 11))
        task.completedAt = date(day, hour, month: month)
        return task
    }

    @Test("Each of the last seven days counts what was done on it, today last")
    func perDay() {
        let tasks = [done(3), done(3, 23), done(1), done(27, month: 11)]
        let counts = TasksModel.doneByDay(tasks + [TaskItem(title: "Call Mom back", createdAt: date(1, 8, month: 11))], endingOn: date(3, 12), in: calendar)
        #expect(counts == [1, 0, 0, 0, 1, 0, 2])
    }

    @Test("Days before the week and after now aren't counted")
    func outside() {
        let counts = TasksModel.doneByDay([done(4), done(26, month: 11)], endingOn: date(3, 12), in: calendar)
        #expect(counts == [0, 0, 0, 0, 0, 0, 0])
    }
}
