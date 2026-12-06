import Foundation
import Testing
import TotalityCore
@testable import TotalityHealth

/// Health's case of the two-user test (definition of done). Goals have no server row in this step, so the
/// case is on the device: another account on the same iPhone, with its own key, reads none of the first
/// one's goals or body details, and its own never overwrite them.
@Suite struct HealthTwoUserTests {
    @Test func anotherAccountOnTheSamePhoneSeesNothing() async throws {
        let store = MemoryBlobStore()
        let a = HealthBook(store: store, rootKey: try ContentRootKey.generate())
        let body = BodyDetails(kilograms: 72, centimetres: 168, age: 41, formula: .female, activity: .light, aim: .lose)
        try await a.save(HealthSettings(goals: GoalCalculator.goals(for: body), goalsSet: true, body: body))

        let b = HealthBook(store: store, rootKey: try ContentRootKey.generate())
        #expect(await b.load() == HealthSettings())
        try await b.save(HealthSettings(goals: .starting, goalsSet: true))
        #expect(await a.load().body == body)
        #expect(store.all.count == 2, "each account's blob has its own name")
    }
}
