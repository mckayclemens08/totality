import Foundation
import Testing
@testable import TotalityHiking

@Suite struct HikeMonthlyTotalsTests {
    private let locale = Locale(identifier: "en_US")

    @Test("Local midnight includes the first hike and excludes the start of the next month")
    func monthBoundaries() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Denver"))
        let start = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 1)))
        let end = try #require(calendar.date(from: DateComponents(year: 2027, month: 1, day: 1)))
        let now = end.addingTimeInterval(-1)
        let first = hike(at: start)
        let last = hike(at: now)
        let hikes = [hike(at: start.addingTimeInterval(-1)), first, last, hike(at: end)]

        let december = HikeStatistics.monthlyTotals(for: hikes, at: now, calendar: calendar)
        #expect(december.hikes == 2)
        #expect(december.metres == first.metres + last.metres)
        #expect(december.climb == 1000)
        #expect(HikeStatistics(hikes: hikes, period: .month, now: now, calendar: calendar).totals == december)

        let january = HikeStatistics.monthlyTotals(for: hikes, at: end, calendar: calendar)
        #expect(january.hikes == 1)

        // The same instant is already January in UTC.
        calendar.timeZone = .gmt
        #expect(HikeStatistics.monthlyTotals(for: hikes, at: now, calendar: calendar).hikes == 2)
        #expect(HikeStatistics.monthlyTotals(for: [first], at: now, calendar: calendar).hikes == 0)
    }

    @Test("Monthly distance and elevation use the selected units")
    func units() {
        let calendar = Calendar(identifier: .gregorian)
        let date = Date(timeIntervalSince1970: 1_797_340_800)
        let totals = HikeStatistics.monthlyTotals(for: [hike(at: date)], at: date, calendar: calendar)
        let imperial = HikeUnits(metric: false)
        let metric = HikeUnits(metric: true)

        #expect(imperial.monthlyDistance(totals.metres, locale: locale) == "0.6 mi")
        #expect(imperial.height(totals.climb) == "1,640 ft")
        #expect(metric.monthlyDistance(totals.metres, locale: locale) == "1 km")
        #expect(metric.height(totals.climb) == "500 m")
        #expect(imperial.monthlyDistance(24.6 * 1609.344, locale: locale) == "24.6 mi")
    }

    @Test("An empty month has zero distance, count and elevation")
    func emptyMonth() {
        let calendar = Calendar(identifier: .gregorian)
        let date = Date(timeIntervalSince1970: 1_797_340_800)
        let totals = HikeStatistics.monthlyTotals(for: [], at: date, calendar: calendar)
        let imperial = HikeUnits(metric: false)
        let metric = HikeUnits(metric: true)

        #expect(totals == HikeStatistics.Totals())
        #expect(imperial.monthlyDistance(totals.metres, locale: locale) == "0 mi")
        #expect(imperial.height(totals.climb) == "0 ft")
        #expect(metric.monthlyDistance(totals.metres, locale: locale) == "0 km")
        #expect(metric.height(totals.climb) == "0 m")
    }

    private func hike(at start: Date) -> Hike {
        Hike(
            title: "Ensign Peak", startedAt: start, endedAt: start.addingTimeInterval(1800), seconds: 1800,
            segments: [walk(points: 101, step: 10, rise: 5)]
        )
    }
}
