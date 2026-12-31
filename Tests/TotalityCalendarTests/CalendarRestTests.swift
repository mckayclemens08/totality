import Foundation
import Testing
import TotalityCore
@testable import TotalityCalendar

/// Stage 7, piece 04b: what the mockup's pages kept from before, and tasks, birthdays and groups on them.
@MainActor
struct CalendarRestTests {
    private let devices = FakeDevices()
    private let reminders = FakeReminders()
    private let blobs = MemoryBlobs()
    private let key = try! ContentRootKey.generate()

    private func model(mode: CalendarModel.Mode = .month, registry: ModuleRegistry? = nil, defaults: UserDefaults? = nil) -> CalendarModel {
        CalendarModel(
            vault: CalendarVault(store: blobs, rootKey: key), devices: devices, reminders: reminders, registry: registry,
            startingMode: mode, display: Dates.calendar(), weekSpan: 3,
            defaults: defaults ?? UserDefaults(suiteName: "totality.tests.\(UUID().uuidString)")!, now: { Dates.date(2026, 10, 15, 8, 30) }
        )
    }

    @Test func theStripShowsTheChosenDaysWholeWeek() {
        let model = model(mode: .day)
        #expect(model.stripDays.count == 7)
        #expect(model.stripDays.contains(model.selectedDay))
        #expect(model.stripDays.first == CalendarDay(Dates.date(2026, 10, 11), in: model.display))
    }

    @Test func theWeekNumberShowsUntilTurnedOff() {
        let defaults = UserDefaults(suiteName: "totality.tests.\(UUID().uuidString)")!
        let model = model(defaults: defaults)
        #expect(model.showsWeekNumber)
        model.showsWeekNumber = false
        #expect(self.model(defaults: defaults).showsWeekNumber == false)
    }

    @Test func todaysListSaysDoneNowAndHowSoon() {
        let model = model()
        func standing(_ start: Date, _ end: Date, next: Bool = false) -> String? {
            let item = AgendaItem(id: "a", title: "A", start: start, end: end, isAllDay: false)
            return model.standing(of: CalendarEntry(source: .linked(item)), isNext: next)
        }
        #expect(standing(Dates.date(2026, 10, 15, 7), Dates.date(2026, 10, 15, 8)) == "Done")
        #expect(standing(Dates.date(2026, 10, 15, 8), Dates.date(2026, 10, 15, 9)) == "Now")
        #expect(standing(Dates.date(2026, 10, 15, 9, 10), Dates.date(2026, 10, 15, 10)) == "in 40 min")
        #expect(standing(Dates.date(2026, 10, 15, 14), Dates.date(2026, 10, 15, 15), next: true) == "Next")
    }

    @Test func tasksAndBirthdaysAreOnTheMonthAndTheListAndOpenTheirSource() async throws {
        let task = AgendaItem(id: "t", title: "Charge lamp", start: Dates.date(2026, 10, 15, 13), end: Dates.date(2026, 10, 15, 14), isAllDay: false, module: .tasks)
        let birthday = AgendaItem(id: "b", title: "Leo’s birthday", start: Dates.date(2026, 10, 18), end: Dates.date(2026, 10, 19), isAllDay: true, module: .contacts)
        let model = model(registry: try ModuleRegistry(handlers: [FakeAgenda(items: [task, birthday])]))
        await model.load()
        await model.loadLinked(days: model.linkedDays)
        #expect(model.listing(on: model.today).map(\.title) == ["Charge lamp"])
        model.mode = .schedule
        await model.loadLinked(days: model.linkedDays)
        #expect(model.listDays.flatMap(\.entries).map(\.title) == ["Charge lamp", "Leo’s birthday"])
        var opened: [String] = []
        model.onOpenLinked = { opened.append($0.id) }
        for entry in model.listDays.flatMap(\.entries) { #expect(model.openLinked(entry)) }
        #expect(opened == ["t", "b"])
    }

    @Test func aGroupEventIsTheOccurrenceThatWasTapped() async throws {
        let group = FakeGroups([
            AgendaItem(id: "group.room.one", title: "Hike", start: Dates.date(2026, 10, 15, 9), end: Dates.date(2026, 10, 15, 10), isAllDay: false),
            AgendaItem(id: "group.room.two", title: "Hike", start: Dates.date(2026, 10, 22, 9), end: Dates.date(2026, 10, 22, 10), isAllDay: false),
        ])
        let model = model(registry: try ModuleRegistry(handlers: [], groupEvents: group))
        await model.load()
        let later = try #require(model.entries(on: CalendarDay(Dates.date(2026, 10, 22), in: model.display)).first)
        #expect(later.start == Dates.date(2026, 10, 22, 9))
        #expect(later.id != model.entries(on: model.today).first?.id)
        // It's the Calendar's to show, not another module's.
        #expect(!model.openLinked(later))
    }

    @Test func googleEventsTakeTheDefaultsOnlyWhenAskedAndNeverAfterTheyWereRemoved() {
        var event = DeviceEvent(
            id: "google-x", title: "Review", location: "", notes: "", start: Dates.date(2026, 10, 16, 12), end: Dates.date(2026, 10, 16, 13),
            isAllDay: false, calendarTitle: "Work"
        )
        event.origin = .google(account: "a@example.com", link: nil)
        var settings = CalendarAlertDefaults()
        func plan(_ defaults: CalendarAlertDefaults?, silenced: Set<String> = []) -> Int {
            ReminderPlanner.planning(
                for: [], now: Dates.date(2026, 10, 15), display: Dates.calendar(), device: [event],
                googleDefaults: defaults, silenced: silenced
            ).planned.count
        }
        #expect(plan(nil) == 0)
        settings.google = true
        #expect(plan(settings) == 1)
        #expect(plan(settings, silenced: ["google-x"]) == 0)
    }

    @Test func savedDefaultsFromBeforeStillRead() throws {
        let old = Data(#"{"timed":[5],"allDay":[0],"allDayMinute":480}"#.utf8)
        let read = try JSONDecoder().decode(CalendarAlertDefaults.self, from: old)
        #expect(read.timed == [5] && !read.google)
    }
}

@MainActor
private final class FakeGroups: GroupEventSource {
    let items: [AgendaItem]
    init(_ items: [AgendaItem]) { self.items = items }
    var groupLayers: [GroupLayer] { [] }
    func setVisible(_ visible: Bool, group: String) {}
    func groupEvents(from start: Date, to end: Date) -> [AgendaItem] { items.filter { $0.touches(from: start, to: end) } }
    func openGroupChannel(_ ref: ContentRef, in group: String) -> Bool { false }
}

private struct FakeAgenda: AgendaProvider {
    let module = ModuleID.tasks
    let kinds: Set<ContentKind> = [.note]
    let items: [AgendaItem]
    func agenda(from start: Date, to end: Date) async -> [AgendaItem] { items.filter { $0.touches(from: start, to: end) } }
}
