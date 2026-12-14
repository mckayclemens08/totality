import Foundation
import Testing
@testable import TotalityMusic

@Suite("Music listening history")
struct ListeningHistoryTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Denver")!
        calendar.firstWeekday = 1
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 0, minute: Int = 0) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)))
    }

    @Test func accumulatesSessionsByLocalDayAndSplitsAtMidnight() throws {
        let start = try date(2026, 12, 1, hour: 23, minute: 59)
        let end = start.addingTimeInterval(90)
        let first = ListeningHistory.accumulating([:], from: start, to: end, calendar: calendar)
        let later = try date(2026, 12, 2, hour: 9)
        let totals = ListeningHistory.accumulating(
            first, from: later, to: later.addingTimeInterval(120), calendar: calendar
        )
        #expect(totals == ["2026-12-01": 60, "2026-12-02": 150])
    }

    @Test func retainsTodayAndThePrevious59LocalDays() throws {
        let today = try date(2026, 12, 3)
        let totals: ListeningHistory.Totals = [
            "2026-10-04": 10, "2026-10-05": 20, "2026-12-03": 30,
        ]
        #expect(ListeningHistory.retained(totals, on: today, calendar: calendar) == [
            "2026-10-05": 20, "2026-12-03": 30,
        ])
    }

    @Test func usesCalendarBoundariesWhenDaylightSavingShortensADay() throws {
        let start = try date(2026, 3, 8)
        let end = try date(2026, 3, 9, minute: 1)
        let totals = ListeningHistory.accumulating([:], from: start, to: end, calendar: calendar)
        #expect(totals == ["2026-03-08": 23 * 60 * 60, "2026-03-09": 60])
    }

    @Test func weekStartsMondayEvenInASundayFirstCalendar() throws {
        let wednesday = try date(2026, 12, 2)
        let totals: ListeningHistory.Totals = [
            "2026-11-29": 600, "2026-11-30": 14_400, "2026-12-02": 9_600, "2026-12-07": 900,
        ]
        let week = ListeningHistory.week(totals, containing: wednesday, calendar: calendar)
        #expect(week.seconds == [14_400, 0, 9_600, 0, 0, 0, 0])
        #expect(week.todayIndex == 2)
        #expect(week.total == 24_000)
        #expect(ListeningHistory.summary(for: week.total) == "6h 40m listened")
        #expect(ListeningHistory.summary(for: 720) == "12m listened")
        #expect(ListeningHistory.summary(for: 0) == "Nothing yet this week")
    }

    @Test func barsUseAtLeastThirtyMinutesAndAnEmptyWeekStaysFlat() {
        #expect(ListeningHistory.barFractions(for: [45, 0]) == [0.025, 0])
        #expect(ListeningHistory.barFractions(for: [900, 1800, 0, 3600]) == [0.25, 0.5, 0, 1])
        let empty = Array(repeating: 0.0, count: 7)
        #expect(ListeningHistory.barFractions(for: empty) == empty)
    }

    @Test func measuresSecondsSpentPlayingAtDifferentRatesAndIgnoresAStallOrSeek() {
        let start = Date(timeIntervalSince1970: 0)
        let instant = ContinuousClock.now
        let previous = ListeningSample(position: 10, date: start, instant: instant)
        let fast = ListeningSample(position: 14, date: start.addingTimeInterval(2), instant: instant + .seconds(2))
        let stalled = ListeningSample(position: 10, date: start.addingTimeInterval(2), instant: instant + .seconds(2))
        let seek = ListeningSample(position: 70, date: start.addingTimeInterval(2), instant: instant + .seconds(2))
        #expect(ListeningSample.elapsed(from: previous, to: fast, rate: 2) == 2)
        #expect(ListeningSample.elapsed(from: previous, to: stalled, rate: 1) == 0)
        #expect(ListeningSample.elapsed(from: previous, to: seek, rate: 1) == 0)
    }
}
