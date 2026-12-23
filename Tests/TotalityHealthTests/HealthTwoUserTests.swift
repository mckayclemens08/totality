import Foundation
import Testing
import TotalityCore
@testable import TotalityHealth

/// Health's case of the two-user test (definition of done). Both the local-only book and the synced vault
/// isolate each account cryptographically: another account on the same iPhone or handed another user's sealed
/// objects reads nothing and cannot forge or overwrite the first user's items.
@Suite struct HealthTwoUserTests {
    @Test func anotherAccountOnTheSamePhoneSeesNothingInBook() async throws {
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

    @Test func anotherAccountCantReadOrReplaceVaultItems() async throws {
        let sharedStore = MemoryBlobStore()
        let keyA = try ContentRootKey.generate()
        let keyB = try ContentRootKey.generate()
        let vaultA = HealthVault(store: sharedStore, rootKey: keyA)
        let vaultB = HealthVault(store: sharedStore, rootKey: keyB)

        let t0 = Date(timeIntervalSince1970: 1_765_000_000)
        let food = FoodItem.custom(name: "Secret Oats", per100g: Nutrients(kilocalories: 380, protein: 13, carbs: 67, fat: 7))
        let exercise = Exercise.custom(name: "Secret Lift", muscle: .chest, equipment: .barbell)
        let workout = Workout(
            title: "Upper A", startedAt: t0, endedAt: t0.addingTimeInterval(2400),
            entries: [WorkoutEntry(exerciseID: exercise.id, sets: [WorkoutSet(kilograms: 85, reps: 5, isDone: true)])]
        )
        let day = FoodDay(
            day: "2026-12-06",
            entries: [FoodEntry(meal: .breakfast, food: food, grams: 100, loggedAt: t0)],
            updatedAt: t0
        )
        let settings = HealthSettings(goals: HealthGoals(kilocalories: 2400, protein: 160, carbs: 240, fat: 80, steps: 9000), goalsSet: true)

        try await vaultA.save(.workout(workout))
        try await vaultA.save(.foodDay(day))
        try await vaultA.save(.library(HealthLibrary(foods: [food], exercises: [exercise])))
        try await vaultA.save(.settings(settings))

        // Sealed blobs reveal no food names, lifts, workout titles, or numbers.
        for blob in sharedStore.all.values {
            let text = String(decoding: blob, as: UTF8.self)
            #expect(!text.contains("Secret Oats"))
            #expect(!text.contains("Upper A"))
            #expect(!text.contains("2400"))
        }

        // B sharing the same device store sees zero of A's items.
        let bRead = try await vaultB.everything()
        #expect(bRead.workouts.isEmpty)
        #expect(bRead.days.isEmpty)
        #expect(bRead.library.foods.isEmpty)
        #expect(bRead.library.exercises.isEmpty)
        #expect(bRead.settings == nil)
        #expect(bRead.unreadable == 4)

        // B's sync vault rejects A's sealed object directly, and A rejects B's forged replacement or wrong kind.
        let sealedWorkout = try #require(try await vaultA.sealedObject(workout.id))
        let separateB = HealthVault(store: MemoryBlobStore(), rootKey: keyB)
        await #expect(throws: CryptoError.authenticationFailed) { try await separateB.store(sealedWorkout, ifLocalHash: nil) }

        let theirWorkout = Workout(title: "Theirs", startedAt: t0, endedAt: t0.addingTimeInterval(1200))
        try await separateB.save(.workout(theirWorkout))
        let forged = try #require(try await separateB.sealedObject(theirWorkout.id))
        let swapped = SealedObject(id: workout.id, kind: .healthItem, meta: forged.meta, body: nil)
        await #expect(throws: CryptoError.authenticationFailed) { try await vaultA.store(swapped, ifLocalHash: sealedWorkout.hash) }

        let relabelled = SealedObject(id: workout.id, kind: .task, meta: sealedWorkout.meta, body: nil)
        await #expect(throws: CryptoError.authenticationFailed) { try await vaultA.store(relabelled, ifLocalHash: sealedWorkout.hash) }

        #expect(try await vaultA.everything().workouts == [workout])
    }
}
