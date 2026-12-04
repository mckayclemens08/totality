import Testing
@testable import TotalityTasks

@Test func upcomingWeekCountsTasksOnceWithinSevenDays() {
    let today = day(2026, 11, 15)
    let tasks = [
        TaskItem(title: "Renew passport", when: day(2026, 11, 18), deadline: day(2026, 11, 17), createdAt: agreed),
        TaskItem(title: "Return library books", deadline: day(2026, 11, 22), createdAt: agreed),
        TaskItem(title: "Book dentist", when: today, createdAt: agreed),
        TaskItem(title: "Pack for the trip", when: day(2026, 11, 23), createdAt: agreed),
        TaskItem(title: "Pick up glasses", when: day(2026, 11, 19), createdAt: agreed, completedAt: agreed),
    ]
    #expect(TaskStateTotals.upcomingWeek(from: tasks, today: today, in: denver) == 2)
    #expect(TaskStateTotals.upcomingWeek(from: [], today: today, in: denver) == 0)
}

@Test func doneTodayCountsAllCompletionsOnTheLocalDay() {
    let today = day(2026, 11, 15)
    let tasks = [
        TaskItem(title: "Pay the water bill", createdAt: agreed, completedAt: moment(2026, 11, 15, 0)),
        TaskItem(title: "Renew passport", when: day(2026, 11, 16), createdAt: agreed, completedAt: moment(2026, 11, 15, 23)),
        TaskItem(title: "Call the dentist", createdAt: agreed, completedAt: moment(2026, 11, 14, 23)),
        TaskItem(title: "Return library books", createdAt: agreed),
    ]
    #expect(TaskStateTotals.doneToday(from: tasks, today: today, in: denver) == 2)
    #expect(TaskStateTotals.doneToday(from: [], today: today, in: denver) == 0)
}
