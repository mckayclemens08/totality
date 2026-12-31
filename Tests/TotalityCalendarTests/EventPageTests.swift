import Foundation
import Testing
import TotalityCore
@testable import TotalityCalendar

struct RepeatSpacingTests {
    private var denver: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Denver")!
        return calendar
    }

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 9) -> Date {
        denver.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
    }

    private func days(_ start: Date, _ rule: RepeatRule, _ first: CalendarDay, _ last: CalendarDay) -> [String] {
        let event = CalendarEvent(title: "A", start: start, end: start.addingTimeInterval(3600), timeZoneID: "America/Denver", repeatRule: rule)
        return event.occurrences(from: first, through: last, in: denver).map {
            let p = denver.dateComponents([.month, .day, .hour], from: $0.start)
            return "\(p.month!)/\(p.day!) \(p.hour!)"
        }
    }

    @Test func everyTwoWeeksOnTwoDaysKeepsItsWallTimeAcrossTheClockChange() {
        // Tuesday 27 October 2026; clocks go back on 1 November.
        let rule = RepeatRule(frequency: .weekly, spacing: RepeatSpacing(interval: 2, weekdays: [3, 5]))
        #expect(days(date(2026, 10, 27), rule, CalendarDay(year: 2026, month: 10, day: 1), CalendarDay(year: 2026, month: 11, day: 30))
            == ["10/27 9", "10/29 9", "11/10 9", "11/12 9", "11/24 9", "11/26 9"])
        // Far from the start the same weeks are on.
        #expect(days(date(2026, 10, 27), rule, CalendarDay(year: 2027, month: 10, day: 24), CalendarDay(year: 2027, month: 11, day: 6))
            == ["10/26 9", "10/28 9"])
    }

    @Test func monthEndsAndLeapYearsSkipDatesThatDoNotExist() {
        let halfYear = RepeatRule(frequency: .monthly, spacing: RepeatSpacing(interval: 6))
        #expect(days(date(2026, 8, 31), halfYear, CalendarDay(year: 2026, month: 8, day: 1), CalendarDay(year: 2027, month: 12, day: 31))
            == ["8/31 9", "8/31 9"])
        let leap = CalendarEvent(title: "A", start: date(2028, 2, 29), end: date(2028, 2, 29, 10), timeZoneID: "America/Denver",
                                 repeatRule: RepeatRule(frequency: .yearly, spacing: RepeatSpacing(interval: 2)))
        let found = leap.occurrences(from: CalendarDay(year: 2028, month: 1, day: 1), through: CalendarDay(year: 2036, month: 12, day: 31), in: denver)
        #expect(found.map { denver.component(.year, from: $0.start) } == [2028, 2032, 2036])
    }

    @Test func movedSeriesRotatesItsWeekdaysAndKeepsTheOnWeeks() {
        // Thursday and Saturday every two weeks, moved two days on: Saturday and Monday, still paired.
        let spacing = RepeatSpacing(interval: 2, weekdays: [5, 7]).rotated(by: 2)
        let rule = RepeatRule(frequency: .weekly, spacing: spacing)
        #expect(days(date(2026, 1, 10), rule, CalendarDay(year: 2026, month: 1, day: 1), CalendarDay(year: 2026, month: 1, day: 27))
            == ["1/10 9", "1/12 9", "1/24 9", "1/26 9"])
    }

    @Test func invitationFilesCarryTheSpacingAndOlderVersionsStillRead() throws {
        let rule = RepeatRule(frequency: .weekly, spacing: RepeatSpacing(interval: 3, weekdays: [3, 5]))
        #expect(rule.rrule == "FREQ=WEEKLY;INTERVAL=3;BYDAY=TU,TH")
        #expect(rule.words == "Every 3 weeks on Tue, Thu")
        #expect(RepeatRule(frequency: .monthly, spacing: RepeatSpacing(interval: 6)).words == "Every 6 months")
        let file = ["BEGIN:VCALENDAR", "VERSION:2.0", "BEGIN:VEVENT", "UID:x", "SUMMARY:A", "DTSTART:20270105T160000Z",
                    "RRULE:\(rule.rrule)", "END:VEVENT", "END:VCALENDAR", ""].joined(separator: "\r\n")
        let invite = try CalendarInvite(Data(file.utf8), in: denver)
        #expect(invite.frequency == .weekly && invite.spacing == rule.spacing)

        struct Old: Decodable { let frequency: RepeatRule.Frequency }
        #expect(try JSONDecoder().decode(Old.self, from: JSONEncoder().encode(rule)).frequency == .weekly)
        #expect(try JSONDecoder().decode(RepeatRule.self, from: Data(#"{"frequency":"daily"}"#.utf8)).spacing.isPlain)
    }

    @Test func leaveByShowsOnlyOnTheDayAndBeforeTheStart() {
        let now = date(2026, 12, 25, 9)
        #expect(LeaveBy.applies(to: date(2026, 12, 25, 10), now: now, in: denver))
        #expect(!LeaveBy.applies(to: date(2026, 12, 26, 10), now: now, in: denver))
        #expect(!LeaveBy.applies(to: date(2026, 12, 25, 8), now: now, in: denver))
        #expect(LeaveBy.away(24 * 60) == "24 minutes away")
        #expect(HourForecast(temperature: 41, conditions: "Clear", systemImage: "sun.max").words == "41° and clear")
    }
}
