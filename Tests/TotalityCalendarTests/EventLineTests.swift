import Foundation
import Testing
import TotalityCore
@testable import TotalityCalendar

struct EventLineTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Denver")!
        return calendar
    }
    /// Thursday, December 31, 2026, 9:00.
    private var now: Date { date(2026, 12, 31, 9) }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func read(_ text: String, _ locale: String = "en_US") -> EventLine {
        EventLine(text, now: now, calendar: calendar, locale: Locale(identifier: locale))
    }

    @Test func oneLineFillsTitleDayAndTime() {
        let read = read("Lunch with Sam Fri 1pm")
        #expect(read.title == "Lunch with Sam")
        #expect(read.day == date(2027, 1, 1))
        #expect(read.start == 13 * 60)
        var base = EventDraft(start: date(2026, 12, 31, 10), end: date(2026, 12, 31, 11))
        base = read.applied(to: base, base: base, now: now, calendar: calendar)
        #expect(base.start == date(2027, 1, 1, 13))
        #expect(base.end == date(2027, 1, 1, 14))
    }

    @Test func twentyFourHourNoonTomorrowAndRanges() {
        #expect(read("Run 17:30").start == 17 * 60 + 30)
        #expect(read("Run tomorrow noon").day == date(2027, 1, 1))
        #expect(read("Run tomorrow noon").start == 12 * 60)
        #expect(read("Run tomorrow noon").title == "Run")
        let range = read("Review 11-1pm")
        #expect(range.start == 11 * 60)
        #expect(range.end == 13 * 60)
        #expect(read("Review 9:00-10:15").end == 10 * 60 + 15)
    }

    @Test func otherLanguages() {
        #expect(read("Comida mañana 14:00", "es_ES").title == "Comida")
        #expect(read("Comida mañana 14:00", "es_ES").day == date(2027, 1, 1))
        #expect(read("Zahnarzt Freitag 15 Uhr", "de_DE").title == "Zahnarzt")
        #expect(read("Zahnarzt Freitag 15 Uhr", "de_DE").start == 15 * 60)
        #expect(read("Dîner vendredi 20h", "fr_FR").start == 20 * 60)
        #expect(read("Dîner vendredi 20h", "fr_FR").day == date(2027, 1, 1))
    }

    @Test func wordsItCannotReadStayInTheTitle() {
        #expect(read("Move to room 12").title == "Move to room 12")
        #expect(!read("Move to room 12").readSomething)
        #expect(read("Sync 25pm").title == "Sync 25pm")
        #expect(read("Party Feb 30").title == "Party Feb 30")
    }

    @Test func daysThatHavePassed() {
        #expect(read("Taxes Jan 5").day == date(2027, 1, 5))
        #expect(!read("Taxes Jan 5").hasPassed)
        #expect(read("Taxes Jan 5 2026").hasPassed)
        #expect(read("Call today 8am").hasPassed)
        // A time alone that's gone by means tomorrow.
        let base = EventDraft(start: date(2026, 12, 31, 10), end: date(2026, 12, 31, 11))
        #expect(read("Call 8am").applied(to: base, base: base, now: now, calendar: calendar).start == date(2027, 1, 1, 8))
        // Today's own name, with the time gone, is next week's.
        #expect(read("Gym Thu 8am").day == date(2027, 1, 7))
    }
}

struct EventLineCompanionTests {
    @Test func readsTheNameAfterWith() {
        #expect(EventLine.companion(in: "Lunch with Sam") == "Sam")
        #expect(EventLine.companion(in: "Coffee with Sam Okafor") == "Sam Okafor")
        #expect(EventLine.companion(in: "Walk with the dog") == nil)
        #expect(EventLine.companion(in: "Dentist") == nil)
    }

    @Test func aContactAnswersToTheirNameOrNickname() {
        let sam = KnownPerson(id: UUID(), name: "Sam Okafor", nickname: "Sammy", emails: ["sam@example.com"], username: nil, photo: nil)
        #expect(EventLine.answers(sam, to: "sam"))
        #expect(EventLine.answers(sam, to: "Sam Okafor"))
        #expect(EventLine.answers(sam, to: "Sammy"))
        #expect(!EventLine.answers(sam, to: "Sa"))
    }
}
