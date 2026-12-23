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

@Test func aSharedEventIsAddedWithItsNameTimeAndPlace() throws {
    var display = Calendar(identifier: .gregorian)
    display.timeZone = try #require(TimeZone(identifier: "America/Denver"))
    let start = try #require(display.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 1)))
    let source = AppointmentSource(chatID: "!rowan:usetotality.com", title: "Rowan Vale")
    func read(_ text: String) -> AppointmentDraft {
        AppointmentDraft(text: text, source: source, base: EventDraft(start: .distantPast, end: .distantPast), display: display, now: start)
    }
    // As iOS writes it, with its thin and narrow no-break spaces.
    let morning = read("Ridge walk\nWednesday, December 23, 2026\n1:00\u{2009}–\u{2009}2:00\u{202F}AM (MST)\nMarin Headlands")
    #expect(morning.isSharedEvent && !morning.needsTimeConfirmation)
    #expect(morning.event.title == "Ridge walk" && morning.event.location == "Marin Headlands")
    #expect(morning.event.start == start && morning.event.end == start.addingTimeInterval(3_600))
    #expect(morning.event.importedTimeZoneID == "America/Denver")
    // A group's invitation, with a note that isn't its place.
    let invited = read("Invitation (Trail Crew): Ridge hike\nWednesday, December 23, 2026\n1:00\u{2009}–\u{2009}1:30\u{202F}AM (MST)\nNote: Bring water\nand a map")
    #expect(invited.event.title == "Ridge hike" && invited.event.location.isEmpty && invited.event.start == start)
    #expect(invited.event.end == start.addingTimeInterval(1_800) && !invited.needsTimeConfirmation)
    // From someone two zones away, and with no place.
    let eastern = read("Ridge walk\nWednesday, December 23, 2026\n1:00\u{2009}–\u{2009}2:00\u{202F}AM (EST)")
    #expect(eastern.event.start == start.addingTimeInterval(-7_200) && eastern.event.location.isEmpty)
    let allDay = read("Trail day\nWednesday, December 23, 2026\nAll day")
    #expect(allDay.event.isAllDay && allDay.event.start == display.startOfDay(for: start))
    // Times it can't read back exactly still need choosing.
    let overnight = read("Hut night\nWednesday, December 23, 2026\n9:00\u{202F}PM to Thursday, December 24, 2026 at 7:00\u{202F}AM (MST)")
    #expect(overnight.event.title == "Hut night" && overnight.needsTimeConfirmation)
    // The wrong weekday, or an ordinary message, isn't a shared event.
    #expect(!read("Plans\nFriday, December 23, 2026\nAll day").isSharedEvent)
    #expect(read("Private results\nmeet Dec 23 at 1:00 am").event.title.isEmpty)
    let ordinary = read("Confidential results\nWednesday, December 23, 2026\nCall me (privately)\nDo not forward")
    #expect(!ordinary.isSharedEvent && ordinary.event.title.isEmpty && ordinary.event.location.isEmpty)
    // A place typed on two lines is one line in the message, so it's read back whole.
    #expect(EventMessageText.line("Central Library\n\n Room 204 ") == "Central Library, Room 204")
    // Across the clock change the place is named, and both ends are right two zones away.
    let spring = try #require(display.date(from: DateComponents(year: 2027, month: 3, day: 14, hour: 1, minute: 30)))
    #expect(EventMessageText.zone(display.timeZone, from: spring, to: spring.addingTimeInterval(3_600)) == "America/Denver")
    #expect(EventMessageText.zone(display.timeZone, from: start, to: start.addingTimeInterval(3_600)) == "MST")
    var newYork = display
    newYork.timeZone = try #require(TimeZone(identifier: "America/New_York"))
    let crossing = AppointmentDraft(
        text: "Night shift\nSunday, March 14, 2027\n1:30\u{202F}AM\u{2009}–\u{2009}3:30\u{202F}AM (America/Denver)",
        source: source, base: EventDraft(start: .distantPast, end: .distantPast), display: newYork, now: start
    )
    #expect(crossing.event.start == spring && crossing.event.end == spring.addingTimeInterval(3_600))
}
