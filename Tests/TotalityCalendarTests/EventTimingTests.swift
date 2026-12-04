import Foundation
import Testing
@testable import TotalityCalendar

@Test("Timed events show a countdown only within the hour before they start")
func eventCountdown() {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    #expect(EventTiming.countdown(to: start, from: start.addingTimeInterval(-3_600)) == nil)
    #expect(EventTiming.countdown(to: start, from: start.addingTimeInterval(-3_599)) == "in 59 min")
    #expect(EventTiming.countdown(to: start, from: start.addingTimeInterval(-2_400)) == "in 40 min")
    #expect(EventTiming.countdown(to: start, from: start.addingTimeInterval(-1)) == "in 1 min")
    #expect(EventTiming.countdown(to: start, from: start) == nil)
    #expect(EventTiming.countdown(to: start, from: start.addingTimeInterval(1)) == nil)
}
