import Foundation
import Testing
@testable import TotalityReader

@Suite struct WritingMoreTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func label(_ back: TimeInterval) -> String {
        // Thursday 2026-12-31 12:00 UTC.
        let now = Date(timeIntervalSince1970: 1_798_718_400)
        return VersionDate.label(now.addingTimeInterval(-back), now: now, calendar: calendar, locale: Locale(identifier: "en_US"))
    }

    @Test func versionDatesSayTheDayTheShortWay() {
        #expect(label(3600).hasPrefix("Today, "))
        #expect(label(86400).hasPrefix("Yesterday, "))
        #expect(label(2 * 86400).hasPrefix("Tuesday, "))
        #expect(label(30 * 86400).hasPrefix("Dec 1, "))
        #expect(label(400 * 86400).contains("2025"))
    }

    @Test func countsStayHiddenUntilEnabledOrThereIsAGoal() {
        #expect(!WritingReveal.counts(enabled: false, docTarget: nil, dailyTarget: 0))
        #expect(WritingReveal.counts(enabled: true, docTarget: nil, dailyTarget: 0))
        #expect(WritingReveal.counts(enabled: false, docTarget: 500, dailyTarget: 0))
        #expect(WritingReveal.counts(enabled: false, docTarget: nil, dailyTarget: 300))
    }

    @Test func scholarlyToolsWaitUntilUsed() {
        #expect(!WritingReveal.scholarlyTools(text: "Write to me@example.com [here](x)", labels: 0))
        #expect(WritingReveal.scholarlyTools(text: "As shown [@shepherd1977].", labels: 0))
        #expect(WritingReveal.scholarlyTools(text: "", labels: 1))
    }

    @Test func typedGoals() {
        #expect(WritingReveal.goal("") == nil)
        #expect(WritingReveal.goal("0") == nil)
        #expect(WritingReveal.goal("1,200") == 1200)
    }
}
