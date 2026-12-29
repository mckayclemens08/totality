import Foundation
import Testing
import TotalityCore
@testable import TotalityClock

/// Clock two-user device case (docs/two-user-test-plan.md §§1–2; complements `ClockTwoUserTests` in `ClockTests.swift`).
/// §2 cases:
/// 1. Cross-key: `store(_:ifLocalHash:)` refuses another account's sealed Clock items with `CryptoError.authenticationFailed`.
/// 2. Forged ID swap: relabeling B's sealed item with A's ID fails with `CryptoError.authenticationFailed` without altering A's cities.
/// 3. Same-phone switch: second key sees `nil` for both `loadDevice()` and `loadItems()` on shared storage.
/// 4-5. Sharing / block: N/A (Clock alarms, timers, and world cities are private per account and never shared).
@Suite struct ClockAccountSwitchTwoUserTests {
    @MainActor @Test func savedAlarmIsVisibleBeforeRescheduling() async throws {
        let book = ClockBook(store: MemoryBlobs(), rootKey: try .generate())
        let alarm = ClockAlarm(hour: 6, minute: 10, label: "Flight")
        try await book.save(ClockDevice(alarms: [alarm]))
        let model = ClockModel(book: book, scheduler: FakeAlarms(), calendar: denver,
                               defaults: try #require(UserDefaults(suiteName: UUID().uuidString)), now: { friday })
        await model.loadStoredForHome()
        #expect(model.phase == .ready)
        #expect(model.device.alarms.first?.id == alarm.id)
        #expect(model.glance != nil)
    }

    @MainActor @Test func secondAccountCannotInheritTheFirst() async throws {
        let store = MemoryBlobs()
        let a = ClockBook(store: store, rootKey: try .generate())
        let b = ClockBook(store: store, rootKey: try .generate())
        try await a.save(ClockDevice(alarms: [ClockAlarm(hour: 6, minute: 10, label: "Flight")]))
        _ = try await a.save(ClockItems(cities: [WorldCity(name: "Marigold City", timeZoneID: "UTC", order: 0, updatedAt: Date())]))
        #expect(try await b.loadDevice() == nil)
        #expect(try await b.loadItems() == nil)
        #expect(try await a.loadDevice()?.alarms.first?.label == "Flight")
    }

    @Test func anotherPersonCantReadOrSwapClockItems() async throws {
        let a = ClockBook(store: MemoryBlobs(), rootKey: try .generate())
        let b = ClockBook(store: MemoryBlobs(), rootKey: try .generate())

        let itemsA = ClockItems(cities: [WorldCity(name: "Marigold City", timeZoneID: "UTC", order: 0, updatedAt: Date())])
        _ = try await a.save(itemsA)
        let idA = try #require(try await a.sealedObjectIDs().first)
        let sealedA = try #require(try await a.sealedObject(idA))

        await #expect(throws: CryptoError.authenticationFailed) { try await b.store(sealedA, ifLocalHash: nil) }
        #expect(try await b.loadItems() == nil)

        let itemsB = ClockItems(cities: [WorldCity(name: "Juniper City", timeZoneID: "UTC", order: 0, updatedAt: Date())])
        _ = try await b.save(itemsB)
        let idB = try #require(try await b.sealedObjectIDs().first)
        let sealedB = try #require(try await b.sealedObject(idB))
        let swapped = SealedObject(id: idA, kind: .clockItems, meta: sealedB.meta, body: sealedB.body)
        await #expect(throws: CryptoError.authenticationFailed) { try await a.store(swapped, ifLocalHash: sealedA.hash) }
        #expect(try await a.loadItems()?.shownCities.map(\.name) == ["Marigold City"])
    }

    /// Signing out silences the account's alarms, timers and bedtime, and coming back sets them again.
    @MainActor @Test func leavingStopsEverythingAndReturningSetsItAgain() async throws {
        let store = MemoryBlobs()
        let rootA = try ContentRootKey.generate()
        let phone = FakeAlarms()
        let time = TestClock(friday)
        func open(_ key: ContentRootKey) throws -> ClockModel {
            let settings = try #require(UserDefaults(suiteName: UUID().uuidString))
            let model = ClockModel(
                book: ClockBook(store: store, rootKey: key), scheduler: phone, calendar: denver, defaults: settings, now: { time.date })
            model.alarmsAllowed = { true }
            model.timersAllowed = { true }
            return model
        }
        let a = try open(rootA)
        await a.load()
        let alarm = ClockAlarm(hour: 6, minute: 10, label: "Oncology appointment")
        await a.save(alarm)
        await a.startTimer(seconds: 3600, label: "Medication")
        var sleep = a.device.sleep
        sleep.isOn = true
        await a.save(sleep)
        let timer = try #require(a.timers.first)
        #expect(phone.alarms[alarm.id] != nil && phone.timers[timer.id] != nil && phone.bedtime != nil)

        await a.stopForAccountChange()
        #expect(phone.alarms.isEmpty && phone.timers.isEmpty && phone.bedtime == nil)
        #expect(a.alarms.isEmpty && a.timers.isEmpty && a.items.cities.isEmpty)
        // A switch flipped late, or a screen still open, can't set anything again.
        await a.alertSwitchesChanged()
        await a.save(alarm)
        await a.load()
        #expect(phone.alarms.isEmpty && phone.timers.isEmpty && a.phase != .ready)

        let b = try open(try .generate())
        await b.load()
        #expect(phone.alarms.isEmpty && phone.timers.isEmpty)

        time.date = friday.addingTimeInterval(600)
        let back = try open(rootA)
        await back.load()
        #expect(phone.alarms[alarm.id]?.label == "Oncology appointment")
        #expect(phone.timers[timer.id]?.remaining(at: time.date) == 3000)
        #expect(phone.bedtime != nil)
    }

    /// If the last account's alarms were never cancelled, as when its session ended while the app was
    /// closed, the next account's Clock cancels them as it opens.
    @MainActor @Test func openingCancelsAlarmsThatArentThisAccounts() async throws {
        let phone = FakeAlarms()
        try await phone.schedule(ClockAlarm(hour: 6, minute: 10, label: "Oncology appointment"), sound: nil)
        try await phone.start(RunningTimer(label: "Medication", seconds: 600, startedAt: friday), sound: nil, at: friday)
        let b = ClockModel(
            book: ClockBook(store: MemoryBlobs(), rootKey: try .generate()), scheduler: phone, calendar: denver,
            defaults: try #require(UserDefaults(suiteName: UUID().uuidString)), now: { friday })
        await b.load()
        #expect(phone.alarms.isEmpty && phone.timers.isEmpty)

        let alarm = UUID(), timer = UUID()
        #expect(NotificationAlarms.itemIDs(in: [
            NotificationAlarms.alarmID(alarm, "3"), NotificationAlarms.timerID(timer), "clock.bedtime.2", "clock.focus.work", "calendar.x",
        ]) == [alarm, timer])
    }

    @MainActor @Test func focusHistoryStaysWithItsAccount() async throws {
        let mine = try #require(UserDefaults(suiteName: UUID().uuidString))
        let theirs = try #require(UserDefaults(suiteName: UUID().uuidString))
        let time = TestClock(friday)
        func open(_ defaults: UserDefaults) throws -> ClockModel {
            let model = ClockModel(
                book: ClockBook(store: MemoryBlobs(), rootKey: try .generate()), scheduler: FakeAlarms(), defaults: defaults, now: { time.date })
            model.placeFocusAlerts = { _, _ in }
            return model
        }
        let a = try open(mine)
        a.changeFocus(.start)
        time.date = friday.addingTimeInterval(26 * 60)
        a.refreshFocus()
        #expect(a.focus.completedAt.count == 1)
        #expect(try open(theirs).focus == FocusLog())
        await a.stopForAccountChange()
        #expect(a.focus == FocusLog())
        #expect(try open(mine).focus.completedAt.count == 1)
    }
}
