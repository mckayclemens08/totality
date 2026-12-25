import Foundation
import Testing
@testable import TotalityUI

/// The month grid and the words in the shared date field (F8, B14).
struct DateTimeFieldTests {
    private func calendar(firstWeekday: Int = 1) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Denver")!
        calendar.locale = Locale(identifier: "en_US")
        calendar.firstWeekday = firstWeekday
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        calendar().date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    @Test func aMonthLinesUpWithItsWeekdays() {
        let sunday = MonthGrid(containing: date(2026, 12, 26), calendar: calendar())
        #expect(sunday.days.prefix(2).allSatisfy { $0 == nil } && sunday.days[2] == date(2026, 12, 1), "December 2026 starts on a Tuesday")
        #expect(sunday.days.compactMap { $0 }.count == 31)
        #expect(sunday.days.count.isMultiple(of: 7))
        let monday = MonthGrid(containing: date(2026, 12, 26), calendar: calendar(firstWeekday: 2))
        #expect(monday.days[1] == date(2026, 12, 1))
        #expect(MonthGrid.weekdays(calendar(firstWeekday: 2)) == ["M", "T", "W", "T", "F", "S", "S"])
    }

    @Test func aMonthWithAClockChangeHasEachDayOnce() {
        let march = MonthGrid(containing: date(2026, 3, 8), calendar: calendar()).days.compactMap { $0 }
        #expect(march.map { calendar().component(.day, from: $0) } == Array(1...31))
    }

    @Test func anotherMonthOrYearKeepsTheDay() {
        let calendar = calendar()
        let all = Date.distantPast...Date.distantFuture
        #expect(MonthGrid.months(ofYear: date(1962, 1, 1), calendar: calendar).map { calendar.component(.month, from: $0) } == Array(1...12))
        #expect(MonthGrid.moving(date(2000, 1, 31, 9), toMonth: date(1962, 2, 1), in: all, calendar: calendar) == date(1962, 2, 28, 9))
        let years = MonthGrid.years(around: date(2000, 1, 1), in: all, calendar: calendar, now: date(2026, 12, 23))
        #expect(years.first == date(1901, 1, 1) && years.contains(date(1962, 1, 1)) && years.last == date(2076, 1, 1))
        let soon = MonthGrid.years(around: date(2026, 12, 24), in: date(2026, 12, 23)...date(2027, 1, 31), calendar: calendar, now: date(2026, 12, 23))
        #expect(soon == [date(2026, 1, 1), date(2027, 1, 1)])
        #expect(MonthGrid.years(around: date(1850, 5, 5), in: all, calendar: calendar, now: date(2026, 12, 23)).first == date(1850, 1, 1))
    }

    @Test func anotherYearKeepsTheMonthInCalendarsWithLeapMonths() throws {
        var hebrew = Calendar(identifier: .hebrew)
        hebrew.timeZone = .gmt
        // 5784 has a leap month and 5785 doesn't, so the months after it sit one place earlier in 5785.
        let leap = try #require(hebrew.date(from: DateComponents(year: 5784, month: 1, day: 1)))
        let plain = try #require(hebrew.date(from: DateComponents(year: 5785, month: 1, day: 1)))
        #expect(MonthGrid.months(ofYear: leap, calendar: hebrew).count == 13)
        #expect(MonthGrid.months(ofYear: plain, calendar: hebrew).count == 12)
        for month in MonthGrid.months(ofYear: plain, calendar: hebrew) {
            let there = try #require(MonthGrid.month(like: month, inYear: leap, calendar: hebrew))
            #expect(hebrew.component(.month, from: there) == hebrew.component(.month, from: month))
            #expect(MonthGrid.month(like: there, inYear: plain, calendar: hebrew) == month)
        }
    }

    @Test func aDayWithNoYearSaysNone() {
        #expect(DateFieldText.value(date(2000, 1, 1), parts: .date, calendar: calendar(), showsYear: false) == "January 1")
        #expect(MonthGrid(containing: date(2000, 1, 1), calendar: calendar(), aligned: false).days.first == date(2000, 1, 1))
    }

    @Test func choosingADayKeepsTheTimeAndStaysInRange() {
        let range = date(2026, 12, 22, 13, 30)...date(2027, 1, 31)
        let moved = MonthGrid.moving(date(2026, 12, 26, 7, 30), to: date(2026, 12, 28), in: range, calendar: calendar())
        #expect(moved == date(2026, 12, 28, 7, 30))
        #expect(MonthGrid.moving(date(2026, 12, 26, 7, 30), to: date(2026, 12, 22), in: range, calendar: calendar()) == range.lowerBound)
        #expect(MonthGrid.allows(date(2026, 12, 22), in: range, calendar: calendar()), "the rest of today can still be chosen")
        #expect(!MonthGrid.allows(date(2026, 12, 21), in: range, calendar: calendar()))
    }

    @Test func theValueSaysOnlyWhatIsChosen() {
        let now = date(2026, 12, 22)
        let value = { DateFieldText.value(date(2026, 12, 26, 7, 30), parts: $0, calendar: calendar(), now: now).replacingOccurrences(of: "\u{202F}", with: " ") }
        #expect(value([.date, .hourAndMinute]) == "Sat, Dec 26 · 7:30 AM")
        #expect(value(.date) == "Sat, Dec 26")
        #expect(value(.hourAndMinute) == "7:30 AM")
        #expect(DateFieldText.value(date(2027, 1, 2), parts: .date, calendar: calendar(), now: now) == "Sat, Jan 2, 2027")
    }
}
