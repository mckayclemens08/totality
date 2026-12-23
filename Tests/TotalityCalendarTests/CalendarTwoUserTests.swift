import Foundation
import Testing
import TotalityCore
@testable import TotalityCalendar

/// Calendar two-user device case (docs/two-user-test-plan.md §§1–2; server sync uses opaque sealed blobs).
/// §2 cases:
/// 1. Cross-key: decryption and `store` fail with `CryptoError.authenticationFailed` under another key.
/// 2. Forged ID swap: relabeling B's sealed event with A's ID fails with `CryptoError.authenticationFailed` without altering A's event.
/// 3. Same-phone switch: second key reads an empty event list on shared storage (`GoogleCalendarTwoUserTests` covers Google cache isolation).
/// 4-5. Shared events / chat cards / invite removal: recipient-card vs outsider-placeholder and post-share updates wait for Layer C.
@Suite struct CalendarAccountSwitchTwoUserTests {
    @MainActor @Test func secondAccountCannotInheritTheFirst() async throws {
        let store = MemoryBlobs()
        let a = CalendarVault(store: store, rootKey: try .generate())
        let b = CalendarVault(store: store, rootKey: try .generate())
        let item = Dates.event(Dates.date(2026, 10, 15, 9))
        try await a.save(item)
        await #expect(throws: CryptoError.authenticationFailed) { try await b.event(item.id) }
        #expect(try await b.list().events.isEmpty)
        #expect(try await a.event(item.id).id == item.id)
    }

    @Test func anotherPersonCantReadOrSwapEvents() async throws {
        let a = CalendarVault(store: MemoryBlobs(), rootKey: try .generate())
        let b = CalendarVault(store: MemoryBlobs(), rootKey: try .generate())
        let start = Dates.date(2026, 10, 15, 9)
        let eventA = CalendarEvent(title: "Marigold dentist", start: start, end: start.addingTimeInterval(3_600), timeZoneID: "UTC")
        try await a.save(eventA)
        let sealedA = try #require(try await a.sealedObject(eventA.id))
        await #expect(throws: CryptoError.authenticationFailed) { try await b.store(sealedA, ifLocalHash: nil) }
        #expect(try await b.list().events.isEmpty)

        let eventB = CalendarEvent(title: "Juniper checkup", start: start, end: start.addingTimeInterval(3_600), timeZoneID: "UTC")
        try await b.save(eventB)
        let sealedB = try #require(try await b.sealedObject(eventB.id))
        let swapped = SealedObject(id: eventA.id, kind: sealedA.kind, meta: sealedB.meta, body: sealedB.body)
        await #expect(throws: CryptoError.authenticationFailed) { try await a.store(swapped, ifLocalHash: sealedA.hash) }
        #expect(try await a.list().events.map(\.title) == ["Marigold dentist"])
    }

    @MainActor @Test func aClosedModelHoldsNothing() async throws {
        let vault = CalendarVault(store: MemoryBlobs(), rootKey: try .generate())
        try await vault.save(Dates.event(Dates.date(2026, 10, 15, 9)))
        let model = CalendarModel(
            vault: vault, devices: FakeDevices(), reminders: FakeReminders(), display: Dates.calendar(),
            defaults: try #require(UserDefaults(suiteName: UUID().uuidString))
        )
        await model.load()
        #expect(model.events.count == 1)
        model.request(.day(CalendarDay(year: 2026, month: 10, day: 15)))
        await model.stopForKeyChange()
        #expect(model.events.isEmpty && model.unplanned.isEmpty && model.googleAccounts.isEmpty)
        #expect(model.requestedHit == nil && model.phase == .loading)
        await model.load()
        #expect(model.events.isEmpty && model.phase == .loading)
    }
}
