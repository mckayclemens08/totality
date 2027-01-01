import Foundation
import Testing
import TotalityCore
@testable import TotalityCalendar

/// CAL-01, 02, 06, 11, 14 and 16: what the four views and the More menu show.
@MainActor
struct CalendarViewsTests {
    private let devices = FakeDevices()
    private let reminders = FakeReminders()
    private let blobs = MemoryBlobs()
    private let key = try! ContentRootKey.generate()

    private func model(mode: CalendarModel.Mode = .month, defaults: UserDefaults? = nil) -> CalendarModel {
        CalendarModel(
            vault: CalendarVault(store: blobs, rootKey: key), devices: devices, reminders: reminders, startingMode: mode,
            display: Dates.calendar(), weekSpan: 3,
            defaults: defaults ?? UserDefaults(suiteName: "totality.tests.\(UUID().uuidString)")!, now: { Dates.date(2026, 10, 15, 8, 30) }
        )
    }

    private func draft(_ title: String, year: Int = 2026, month: Int = 10, day: Int = 15, hour: Int = 10) -> EventDraft {
        var draft = EventDraft(start: Dates.date(year, month, day, hour), end: Dates.date(year, month, day, hour + 1))
        draft.title = title
        return draft
    }

    private func deviceEvent(_ title: String, month: Int, day: Int, calendar: String = "work") -> DeviceEvent {
        DeviceEvent(
            id: "\(calendar)-\(title)", title: title, location: "", notes: "", start: Dates.date(2026, month, day, 12), end: Dates.date(2026, month, day, 13),
            isAllDay: false, calendarTitle: "Work"
        )
    }

    private func allow() {
        devices.state = .allowed
        devices.available = [DeviceCalendar(id: "work", title: "Work", account: "iCloud")]
    }

    @Test func titlesAreTheMockupsWords() {
        let model = model()
        #expect(model.frontTitle == "October")
        model.mode = .day
        #expect(model.frontTitle == "Thursday 15")
        model.mode = .week
        #expect(model.frontTitle == "Oct 15 to 17")
        model.mode = .schedule
        #expect(model.frontTitle == "Coming up")
        model.mode = .month
        model.move(by: 3)
        #expect(model.frontTitle == "January 2027")
    }

    @Test func savedEventsAreThereWhenTheCalendarOpensAgain() async {
        #expect(await model().create(draft("Dentist")))
        let again = model()
        await again.load()
        #expect(again.entries(on: again.today).map(\.title) == ["Dentist"])
    }

    @Test func theNextMonthsAreReadBeforeTheSwipe() async throws {
        allow()
        let model = model()
        await model.load()
        let asked = try #require(devices.askedBetween)
        #expect(asked.start <= Dates.date(2026, 9, 1) && asked.end >= Dates.date(2026, 11, 30))
        devices.stored = []
        model.move(by: 1)
        let after = try #require(devices.askedBetween)
        #expect(after.start == asked.start && after.end == asked.end)
    }

    @Test func tomorrowAndFreeTimeCountOnlySwitchedOnCalendars() async {
        allow()
        devices.stored = [deviceEvent("Standup", month: 10, day: 16), deviceEvent("Lunch", month: 10, day: 15)]
        let model = model()
        await model.load()
        #expect(await model.create(draft("Dentist")))
        #expect(model.tomorrowLine.hasPrefix("1 event, first at 12:00"))
        #expect(model.freeTodayLine == "11 hr 30 min free today")
        model.setVisible(false, calendar: devices.available[0])
        await model.refresher.refresh()
        #expect(model.tomorrowLine == "Nothing on")
        #expect(model.freeTodayLine == "12 hr 30 min free today")
    }

    @Test func totalityHasItsOwnSwitchAndANewEventTurnsItBackOn() async {
        let defaults = UserDefaults(suiteName: "totality.tests.\(UUID().uuidString)")!
        let model = model(defaults: defaults)
        await model.load()
        #expect(await model.create(draft("Dentist")))
        model.setShowsOwnEvents(false)
        #expect(model.entries(on: model.today).isEmpty)
        #expect(self.model(defaults: defaults).showsOwnEvents == false)
        #expect(await model.create(draft("Brunch", hour: 12)))
        #expect(model.entries(on: model.today).map(\.title) == ["Dentist", "Brunch"])
    }

    @Test func aDraggedTimeSavesAtThatLength() async throws {
        let model = model(mode: .day)
        await model.load()
        var made = model.newDraft(on: model.today, fromMinute: 13 * 60 + 5, toMinute: 14 * 60 + 40)
        #expect(made.start == Dates.date(2026, 10, 15, 13) && made.end == Dates.date(2026, 10, 15, 14, 45))
        made.title = "Pack car"
        #expect(await model.create(made))
        let again = self.model()
        await again.load()
        let saved = try #require(again.entries(on: again.today).first)
        #expect(saved.end.timeIntervalSince(saved.start) == 105 * 60)
        #expect(again.detail(of: saved).contains(" to "))
    }

    @Test func aHitFromYearsAgoOpens() async throws {
        let model = model()
        await model.load()
        #expect(await model.create(draft("Dentist, crown", year: 2019, month: 3, day: 3)))
        let hits = await model.searchEvents("crown")
        let hit = try #require(hits.first)
        #expect(hit.detail?.contains("2019") == true)
        #expect(model.entry(withID: hit.itemID, on: hit.date)?.title == "Dentist, crown")
    }

    @Test func oldDeviceEventsAreSearchedInPiecesTheSystemCanRead() async {
        allow()
        devices.stored = [deviceEvent("Old review", month: 1, day: 5)]
        let model = model()
        await model.load()
        #expect(await model.searchEvents("old review").count == 1)
        let spans = CalendarSearch.searchSpans(today: model.today, display: model.display)
        #expect(spans.first.map { $0.start < Dates.date(2013, 1, 1) } == true)
        #expect(spans.allSatisfy { $0.duration < 4 * 365 * 86_400 })
        #expect(zip(spans, spans.dropFirst()).allSatisfy { $0.end == $1.start })
    }

    @Test func defaultAlertsTakeSeveralAndCanBeRemoved() {
        var alerts = CalendarModel.alerts([30], setting: 1_440, on: true)
        #expect(alerts.count == 2)
        #expect(CalendarModel.alertsSummary(alerts, allDay: false) == "2 alerts")
        alerts = CalendarModel.alerts(alerts, setting: 30, on: false)
        #expect(CalendarModel.alertsSummary(alerts, allDay: false) == "1 day before")
        #expect(CalendarModel.alertsSummary([], allDay: false) == "None")
    }
}
