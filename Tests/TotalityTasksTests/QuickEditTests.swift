import Foundation
import Testing
@testable import TotalityTasks

@Suite struct QuickEditTests {
    private func parse(_ text: String, now: Date = agreed, ignoring: [String] = [], lists: [String] = []) -> ParsedTask {
        QuickAddParser.parse(text, now: now, calendar: denver, lists: lists, ignoring: ignoring)
    }

    @Test("Repeats typed become real rules")
    func repeats() {
        #expect(parse("Water plants Mondays 8am #home").repeats == .init(unit: .week, weekdays: [2]))
        #expect(parse("Water plants Mondays 8am #home").when == day(2026, 11, 16))
        #expect(parse("Stretch daily").repeats == .init(unit: .day))
        #expect(parse("Standup weekdays").repeats?.weekdays == [2, 3, 4, 5, 6])
        #expect(parse("Pay rent each month").repeats == .init(unit: .month))
        #expect(parse("Gym every Tue, Thu and sat").repeats?.weekdays == [3, 5, 7])
        #expect(parse("Water fern every other week").repeats?.interval == 2)
        #expect(parse("Call Mum every second Monday").repeats == nil)
        #expect(parse("Call Mum every second Monday").title == "Call Mum every second Monday")
    }

    @Test("Every 2 weeks after I finish counts from finishing")
    func afterFinish() throws {
        let parsed = parse("Change filter every 2 weeks after I finish")
        #expect(parsed.title == "Change filter")
        let task = parsed.task(defaultPlace: .inbox, defaultWhen: nil, order: 1, now: agreed)
        let rule = try #require(task.repeatRule)
        #expect(rule.kind == .afterFinish && rule.interval == 2 && rule.customUnit == .week)
        #expect(rule.next(after: day(2026, 11, 15), completed: day(2026, 11, 20), in: denver) == day(2026, 12, 4))
    }

    @Test("Month ends, leap years and a change of clocks keep their dates")
    func dates() throws {
        let end = parse("Rent every month on the 31st")
        let first = try #require(end.when)
        #expect(first == day(2026, 11, 30))
        let rule = try #require(end.repeats).rule(start: first)
        #expect(rule.next(after: first, in: denver) == day(2026, 12, 31))
        let leap = try #require(parse("Leap feb 29 2028 yearly").repeats).rule(start: day(2028, 2, 29))
        #expect(leap.next(after: day(2028, 2, 29), in: denver) == day(2029, 2, 28))
        let weekly = RepeatRule.choosing(.week, replacing: nil, on: day(2027, 3, 8), in: denver)
        #expect(weekly.next(after: day(2027, 3, 8), in: denver) == day(2027, 3, 15))
        #expect(weekly.togglingAfterFinish().togglingAfterFinish().kind == .weekly)
    }

    @Test("A removed piece goes back into the title")
    func removing() {
        let parsed = parse("Water plants Mondays 8am", ignoring: ["mondays"])
        #expect(parsed.title == "Water plants Mondays")
        #expect(parsed.repeats == nil && parsed.time == TaskTime(hour: 8))
    }

    @Test("A slash names a list that exists, and no other")
    func lists() {
        #expect(parse("Rake /Spring garden", lists: ["Spring garden"]).listName == "Spring garden")
        #expect(parse("Rake /Spring garden", lists: ["Spring garden"]).title == "Rake")
        #expect(parse("Rake /nowhere", lists: ["House"]).title == "Rake /nowhere")
    }

    @Test("Block times and the weekend read plainly")
    @MainActor func when() {
        #expect([nil, 30, 60, 120].map(ScheduleSheet.blockName) == ["None", "30 min", "1 hour", "2 hours"])
        #expect(ScheduleSheet.weekend(from: day(2026, 11, 15), in: denver) == day(2026, 11, 21))
    }
}
