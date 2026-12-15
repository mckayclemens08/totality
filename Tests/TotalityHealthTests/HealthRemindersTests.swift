import Foundation
import Testing
@testable import TotalityHealth

@Suite struct HealthRemindersTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func at(_ hour: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: hour))!
    }

    @Test func onlyGoalsNotMetArePlanned() {
        let goals = HealthGoals(kilocalories: 2000, protein: 120, carbs: 0, fat: 0, steps: 10_000)
        let plans = HealthReminders.plan(
            goals: goals, intake: HealthIntake(kilocalories: 1550, protein: 130), steps: 12_000, trainedToday: false,
            allowed: { _ in true }, now: at(9), calendar: calendar
        )
        #expect(plans.map(\.key) == ["calories", "workout"])
        #expect(plans.first?.body == "450 kcal left today")
        #expect(plans.first?.at == at(20))
    }

    @Test func switchedOffOrPastTimeIsNotPlanned() {
        let goals = HealthGoals.starting
        let off = HealthReminders.plan(goals: goals, intake: HealthIntake(), steps: nil, trainedToday: false,
                                       allowed: { $0 == "workout" }, now: at(9), calendar: calendar)
        #expect(off.map(\.key) == ["workout"])
        let late = HealthReminders.plan(goals: goals, intake: HealthIntake(), steps: 0, trainedToday: false,
                                        allowed: { _ in true }, now: at(21), calendar: calendar)
        #expect(late.isEmpty)
    }

    @Test func noStepNumberIsNotZeroSteps() {
        let plans = HealthReminders.plan(goals: .starting, intake: HealthIntake(kilocalories: 5000, protein: 500), steps: nil,
                                         trainedToday: true, allowed: { _ in true }, now: at(9), calendar: calendar)
        #expect(plans.isEmpty)
    }
}
