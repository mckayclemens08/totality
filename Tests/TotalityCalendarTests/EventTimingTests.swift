import Foundation
import Testing
import TotalityCore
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

@Test func aSharedEventIsAFixedOccurrenceSummary() throws {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let end = start.addingTimeInterval(3_600)
    let event = CalendarEvent(
        title: "Gear check", location: "Aspen Grove", notes: "Private coordination notes",
        start: start, end: end, timeZoneID: "America/Denver"
    )
    let entry = CalendarEntry(source: .own(.init(event: event, start: start, end: end)))
    let zone = try #require(TimeZone(identifier: "America/Denver"))
    let copy = entry.messageShare(date: "Friday, January 15", time: "8:00–9:00 AM", zone: zone)
    #expect(copy.messageText.contains("Gear check\nFriday, January 15\n8:00–9:00 AM"))
    #expect(copy.messageText.hasSuffix("Aspen Grove") && !copy.messageText.contains(event.notes))
    #expect(copy.link == nil && SharedContentLink.parse(copy.messageText) == nil)
}
