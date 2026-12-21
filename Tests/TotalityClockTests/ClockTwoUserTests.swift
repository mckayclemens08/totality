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
}
