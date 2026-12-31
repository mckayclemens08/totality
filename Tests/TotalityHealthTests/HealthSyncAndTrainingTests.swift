import Foundation
import Testing
import TotalityCore
@testable import TotalityHealth

private final class RecordingHealthSource: HealthReading, @unchecked Sendable {
    private let lock = NSLock()
    var isAvailable = true
    var dayAnswer = HealthDay(date: Date(timeIntervalSince1970: 1_765_000_000), steps: 9120, activeKilocalories: 510, restingHeartRate: 56)
    var weightSamples: [WeighIn] = []
    private var _savedWorkouts: [HealthWorkoutRecord] = []
    private var _savedFoods: [(id: UUID, nutrients: Nutrients, date: Date, version: Int)] = []
    private var _deletedFoods: [UUID] = []

    var savedWorkouts: [HealthWorkoutRecord] { lock.withLock { _savedWorkouts } }
    var savedFoods: [(id: UUID, nutrients: Nutrients, date: Date, version: Int)] { lock.withLock { _savedFoods } }
    var deletedFoods: [UUID] { lock.withLock { _deletedFoods } }

    func requestAccess(_ kinds: Set<HealthReadKind>) async throws {}
    func requestWriteAccess() async throws {}
    func day(_ now: Date) async throws -> HealthDay { dayAnswer }
    func weights(since start: Date) async throws -> [WeighIn] { weightSamples }

    func save(_ workout: HealthWorkoutRecord) async throws {
        lock.withLock { _savedWorkouts.append(workout) }
    }

    func saveFood(_ id: UUID, nutrients: Nutrients, at date: Date, version: Int) async throws {
        lock.withLock { _savedFoods.append((id, nutrients, date, version)) }
    }

    func deleteFood(_ id: UUID) async throws {
        lock.withLock { _deletedFoods.append(id) }
    }
}

private struct FakeFoodLookup: FoodLookup {
    var searchResults: [FoodItem] = []
    var barcodeResults: [String: FoodItem] = [:]

    func search(_ query: String) async throws -> [FoodItem] { searchResults }
    func barcode(_ code: String) async throws -> FoodItem? { barcodeResults[code] }
}

private actor SearchedWords: FoodLookup {
    private(set) var asked: [String] = []
    func search(_ query: String) async throws -> [FoodItem] {
        asked.append(query)
        return []
    }
    func barcode(_ code: String) async throws -> FoodItem? { nil }
}

/// EXT-08: who gets the words is said first, once for each account, and only the words go.
@MainActor
@Suite struct FoodSearchDisclosureTests {
    @Test func nothingTypedLeavesUntilTheAccountWasTold() async throws {
        let store = MemoryBlobStore()
        let key = try ContentRootKey.generate()
        let lookup = SearchedWords()
        func open(_ store: MemoryBlobStore, _ key: ContentRootKey) async -> HealthModel {
            let model = HealthModel(vault: HealthVault(store: store, rootKey: key), book: nil, source: RecordingHealthSource(),
                                    foods: lookup, defaults: isolatedDefaults())
            await model.load()
            return model
        }
        let model = await open(store, key)
        #expect(try await model.searchOutside("yogurt") == nil)
        #expect(await lookup.asked.isEmpty)
        await model.acknowledgeFoodSearch()
        _ = try await model.searchOutside(" yogurt ")
        #expect(await lookup.asked == ["yogurt"])

        #expect(await open(store, key).toldFoodSearch, "told stays told")
        #expect(await !open(MemoryBlobStore(), try .generate()).toldFoodSearch, "another account is told itself")
        #expect(AddFoodSheet.searchDisclosure.contains("Open Food Facts") && AddFoodSheet.searchDisclosure.contains("USDA"))
    }
}

private func isolatedDefaults() -> UserDefaults {
    UserDefaults(suiteName: "health-sync-tests-\(UUID().uuidString)")!
}

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var _now: Date

    init(_ start: Date) { _now = start }
    var now: Date { lock.withLock { _now } }
    func advance(by seconds: TimeInterval) { lock.withLock { _now = _now.addingTimeInterval(seconds) } }
}

private actor HikingActivities {
    private var items: [ActivityItem] = []
    private var held: CheckedContinuation<Void, Never>?
    private var holdNext = false

    var waiting: Bool { held != nil }
    func set(_ items: [ActivityItem]) { self.items = items }
    func holdNextRead() { holdNext = true }
    func finishRead() { held?.resume(); held = nil }

    func read() async -> [ActivityItem] {
        let snapshot = items
        if holdNext {
            holdNext = false
            await withCheckedContinuation { held = $0 }
        }
        return snapshot
    }
}

@Suite struct HealthVaultAndMergeTests {
    @Test func calendarOnlyOffersFinishedOwnedWorkouts() async throws {
        let vault = HealthVault(store: MemoryBlobStore(), rootKey: try .generate())
        let finished = Workout(title: "Push day", startedAt: Date(), endedAt: Date())
        let unfinished = Workout(title: "Training in progress", startedAt: Date())
        try await vault.save(.workout(finished))
        try await vault.save(.workout(unfinished))
        try await vault.save(.routine(Routine(name: "Push routine", exerciseIDs: [])))
        let health = HealthModule(vault: vault)
        let refs = try await health.attachable()
        #expect(refs.map(\.id) == [finished.id])
        let ref = try #require(refs.first)
        #expect(ref.kind == .healthItem && ref.keyRef == .crk(objectID: finished.id))
        try await vault.delete(finished.id)
        #expect(try await health.current(ref) == nil)
        await vault.close()
        await #expect(throws: HealthVaultError.closed) { try await health.attachable() }
    }

    @Test func vaultRoundTripAndDeletion() async throws {
        let store = MemoryBlobStore()
        let key = try ContentRootKey.generate()
        let vault = HealthVault(store: store, rootKey: key)
        let t0 = Date(timeIntervalSince1970: 1_765_000_000)

        let food = FoodItem(id: "usda.100", name: "Oats", per100g: Nutrients(kilocalories: 389, protein: 16.9, carbs: 66.3, fat: 6.9), source: .usda)
        let entry = FoodEntry(meal: .breakfast, food: food, grams: 80, loggedAt: t0)
        let day = FoodDay(day: "2026-12-06", entries: [entry], updatedAt: t0)
        let workout = Workout(title: "Push", startedAt: t0, endedAt: t0.addingTimeInterval(1800))
        let routine = Routine(name: "Push A", exerciseIDs: ["Barbell_Bench_Press_-_Medium_Grip"], updatedAt: t0)
        let library = HealthLibrary(foods: [food], exercises: [], removed: ["usda.old"], savedHikes: ["hike-1"])
        let settings = HealthSettings(goals: HealthGoals(kilocalories: 2300, protein: 150, carbs: 230, fat: 75, steps: 9500), goalsSet: true, updatedAt: t0)

        try await vault.save(.foodDay(day))
        try await vault.save(.workout(workout))
        try await vault.save(.routine(routine))
        try await vault.save(.library(library))
        try await vault.save(.settings(settings))

        let reopened = HealthVault(store: store, rootKey: key)
        let contents = try await reopened.everything()
        #expect(contents.workouts == [workout])
        #expect(contents.routines == [routine])
        #expect(contents.days["2026-12-06"] == day)
        #expect(contents.library == library)
        #expect(contents.settings == settings)
        #expect(contents.unreadable == 0)

        // Wrong key refuses everything cleanly.
        let wrongKeyVault = HealthVault(store: store, rootKey: try ContentRootKey.generate())
        let failed = try await wrongKeyVault.everything()
        #expect(failed.workouts.isEmpty)
        #expect(failed.routines.isEmpty)
        #expect(failed.days.isEmpty)
        #expect(failed.settings == nil)
        #expect(failed.unreadable == 5)

        // Deleting a workout records a tombstone and drops it from sealedObjectIDs.
        try await reopened.delete(workout.id)
        let deleted = try await reopened.deletedObjectIDs()
        #expect(deleted.contains(workout.id))
        let remaining = try await reopened.sealedObjectIDs()
        #expect(!remaining.contains(workout.id))
        #expect(try await reopened.everything().workouts.isEmpty)
    }

    @Test func foodDayAndLibraryMergesRespectTombstonesAndNewerEdits() throws {
        let t0 = Date(timeIntervalSince1970: 1_765_000_000)
        let food = FoodItem(id: "usda.1", name: "Banana", per100g: Nutrients(kilocalories: 89, protein: 1.1, carbs: 22.8, fat: 0.3), source: .usda)

        let keptID = UUID()
        let deletedID = UUID()
        let editedID = UUID()

        let local = FoodDay(
            day: "2026-12-06",
            entries: [
                FoodEntry(id: keptID, meal: .breakfast, food: food, grams: 100, loggedAt: t0, updatedAt: t0),
                FoodEntry(id: editedID, meal: .lunch, food: food, grams: 120, loggedAt: t0.addingTimeInterval(60), updatedAt: t0),
                FoodEntry(id: deletedID, meal: .snacks, food: food, grams: 90, loggedAt: t0.addingTimeInterval(120), updatedAt: t0),
            ],
            removed: [],
            updatedAt: t0
        )
        let remoteID = UUID()
        let remote = FoodDay(
            day: "2026-12-06",
            entries: [
                FoodEntry(id: editedID, meal: .lunch, food: food, grams: 200, loggedAt: t0.addingTimeInterval(60), updatedAt: t0.addingTimeInterval(300)),
                FoodEntry(id: remoteID, meal: .dinner, food: food, grams: 150, loggedAt: t0.addingTimeInterval(180), updatedAt: t0.addingTimeInterval(300)),
            ],
            removed: [deletedID],
            updatedAt: t0.addingTimeInterval(300)
        )

        let mergedDay = FoodDay.merged(local, remote)
        #expect(mergedDay.removed == [deletedID])
        #expect(mergedDay.entries.map(\.id) == [keptID, editedID, remoteID])
        #expect(mergedDay.entries.first { $0.id == editedID }?.grams == 200)

        let libA = HealthLibrary(foods: [food], removed: ["old.1"], savedHikes: ["h1"])
        let custom = FoodItem(id: "custom.2", name: "Shake", per100g: Nutrients(kilocalories: 120, protein: 24, carbs: 3, fat: 1), source: .custom)
        let libB = HealthLibrary(foods: [custom], removed: [food.id], savedHikes: ["h2"])
        let mergedLib = HealthLibrary.merged(libA, libB)
        #expect(mergedLib.foods.map(\.id) == ["custom.2"])
        #expect(mergedLib.removed == ["old.1", food.id])
        #expect(mergedLib.savedHikes == ["h1", "h2"])
    }

    @Test func vaultConflictResolutionPicksNewerWorkoutAndMergesFoodDay() async throws {
        let key = try ContentRootKey.generate()
        let vaultLocal = HealthVault(store: MemoryBlobStore(), rootKey: key)
        let vaultRemote = HealthVault(store: MemoryBlobStore(), rootKey: key)
        let t0 = Date(timeIntervalSince1970: 1_765_000_000)
        let workoutID = UUID()

        let older = Workout(id: workoutID, title: "Old Title", startedAt: t0, updatedAt: t0)
        let newer = Workout(id: workoutID, title: "New Title", startedAt: t0, endedAt: t0.addingTimeInterval(1800), updatedAt: t0.addingTimeInterval(600))
        try await vaultLocal.save(.workout(older))
        try await vaultRemote.save(.workout(newer))

        let localObj = try #require(try await vaultLocal.sealedObject(workoutID))
        let remoteObj = try #require(try await vaultRemote.sealedObject(workoutID))
        #expect(try await vaultLocal.resolveConflict(local: localObj, remote: remoteObj) == .keepRemote)
        #expect(try await vaultLocal.resolveConflict(local: remoteObj, remote: localObj) == .keepLocal)
        #expect(try await vaultLocal.resolveConflict(local: localObj, remote: localObj) == .keepLocal)

        // Food days merge both devices' entries into `.keepMerged`.
        let banana = FoodItem(id: "usda.1", name: "Banana", per100g: Nutrients(kilocalories: 89, protein: 1, carbs: 23, fat: 0.3), source: .usda)
        let apple = FoodItem(id: "usda.2", name: "Apple", per100g: Nutrients(kilocalories: 52, protein: 0.3, carbs: 14, fat: 0.2), source: .usda)
        let dayID = key.derivedID(from: "health-food-day:2026-12-06")
        try await vaultLocal.save(.foodDay(FoodDay(day: "2026-12-06", entries: [FoodEntry(meal: .breakfast, food: banana, grams: 100, loggedAt: t0)])))
        try await vaultRemote.save(.foodDay(FoodDay(day: "2026-12-06", entries: [FoodEntry(meal: .lunch, food: apple, grams: 150, loggedAt: t0.addingTimeInterval(60))])))

        let dayLocal = try #require(try await vaultLocal.sealedObject(dayID))
        let dayRemote = try #require(try await vaultRemote.sealedObject(dayID))
        let resolution = try await vaultLocal.resolveConflict(local: dayLocal, remote: dayRemote)
        guard case .keepMerged(let mergedObj) = resolution else {
            Issue.record("Expected .keepMerged for conflicting food days")
            return
        }
        try await vaultLocal.store(mergedObj, ifLocalHash: dayLocal.hash)
        #expect(try await vaultLocal.everything().days["2026-12-06"]?.entries.count == 2)
    }
}

@MainActor
@Suite struct HealthModelFoodAndTrainingTests {
    @Test func aLocalHikeUpdateWinsOverALateRefreshAndDoesNotWriteToAppleHealth() async throws {
        let source = RecordingHealthSource()
        let activities = HikingActivities()
        let now = Date(timeIntervalSince1970: 1_765_000_000)
        let hike = ActivityItem(id: "north-ridge", module: .hiking, kind: .hike, title: "North Ridge",
                                start: now - 3600, end: now, seconds: 3000, metres: 5400, climb: 310)
        let vault = HealthVault(store: MemoryBlobStore(), rootKey: try .generate())
        let model = HealthModel(vault: vault, book: nil, source: source,
                                activities: { _, _ in await activities.read() },
                                defaults: isolatedDefaults(), now: { now })
        await model.load()
        await model.connect([.steps], saves: true)
        await activities.set([hike])
        await model.reloadActivities()
        #expect(model.activities.map(\.id) == [hike.id])
        #expect(source.savedWorkouts.isEmpty)

        await activities.holdNextRead()
        let older = Task { await model.refresh() }
        while !(await activities.waiting) { await Task.yield() }
        await activities.set([])
        await model.reloadActivities()
        await activities.finishRead()
        await older.value
        #expect(model.activities.isEmpty && source.savedWorkouts.isEmpty)

        await activities.set([hike])
        await model.reloadActivities()
        #expect(source.savedWorkouts.isEmpty)
        async let one: Void = model.refresh()
        async let two: Void = model.refresh()
        _ = await (one, two)
        #expect(source.savedWorkouts.map(\.syncID) == ["totality.hike.north-ridge"])
        await activities.set([])
        await model.reloadActivities()
        #expect(model.activities.isEmpty && source.savedWorkouts.count == 1)
    }
    @Test func settingsMigrateFromBookIntoVaultOnce() async throws {
        let store = MemoryBlobStore()
        let key = try ContentRootKey.generate()
        let book = HealthBook(store: store, rootKey: key)
        let vault = HealthVault(store: store, rootKey: key)
        let body = BodyDetails(kilograms: 75, centimetres: 175, age: 29, formula: .male, activity: .moderate, aim: .keep)
        let goals = HealthGoals(kilocalories: 2450, protein: 150, carbs: 260, fat: 80, steps: 8000)
        try await book.save(HealthSettings(goals: goals, goalsSet: true, body: body))

        let fixedNow = Date(timeIntervalSince1970: 1_765_000_000)
        let model = HealthModel(vault: vault, book: book, source: nil, defaults: isolatedDefaults(), now: { fixedNow })
        await model.load()

        #expect(model.phase == .ready)
        #expect(model.settings.goalsSet)
        #expect(model.goals == goals)
        let stored = try await vault.everything().settings
        #expect(stored?.goals == goals)
        #expect(stored?.body == body)
        #expect(stored?.updatedAt == fixedNow)
    }

    @Test func foodMathServingsAndDiaryLifecycle() async throws {
        let cup = Serving(name: "1 cup", grams: 150)
        let medium = Serving(name: "1 medium", grams: 118)
        let berries = FoodItem(
            id: "usda.2", name: "Blueberries",
            per100g: Nutrients(kilocalories: 57, protein: 0.7, carbs: 14.5, fat: 0.3),
            servings: [cup], source: .usda
        )
        let scaled = berries.nutrients(grams: 150)
        #expect(abs(scaled.kilocalories - 85.5) < 0.01)
        #expect(abs(scaled.carbs - 21.75) < 0.01)

        let now = Date(timeIntervalSince1970: 1_765_020_000)
        #expect(FoodEntry(meal: .snacks, food: berries, grams: 200, loggedAt: now).amountText == "200 g")
        #expect(FoodEntry(meal: .snacks, food: berries, grams: 118, serving: medium, servingCount: 1, loggedAt: now).amountText == "1 medium")
        #expect(FoodEntry(meal: .snacks, food: berries, grams: 300, serving: cup, servingCount: 2, loggedAt: now).amountText == "2 × 1 cup")

        let source = RecordingHealthSource()
        let custom = FoodItem.custom(name: "Greek Yogurt", per100g: Nutrients(kilocalories: 90, protein: 10, carbs: 4, fat: 3))
        let remote = FoodItem(id: "off.999", name: "Yogurt Bar", per100g: Nutrients(kilocalories: 200, protein: 8, carbs: 24, fat: 8), source: .openFoodFacts)
        let vault = HealthVault(store: MemoryBlobStore(), rootKey: try ContentRootKey.generate())
        let model = HealthModel(
            vault: vault, book: nil, source: source,
            foods: FakeFoodLookup(searchResults: [custom, remote], barcodeResults: ["012345": remote]),
            defaults: isolatedDefaults(), now: { now }
        )
        await model.load()
        await model.connect([.steps], saves: true)
        await model.saveFood(custom)

        // Custom foods matching the query are included first and deduplicated against remote hits.
        let results = try await model.searchFoods("yogurt")
        #expect(results.map(\.id) == [custom.id, remote.id])
        #expect(try await model.lookUpBarcode("012345") == remote)

        await model.addFood(berries, grams: 150, serving: cup, count: 1, meal: .breakfast, on: now)
        #expect(abs(model.intake.kilocalories - 85.5) < 0.01)
        #expect(abs(model.kilocaloriesLeft - (model.goals.kilocalories - 85.5)) < 0.01)
        #expect(source.savedFoods.count == 1)

        var entry = try #require(model.foodDay(for: now).entries.first)
        entry.grams = 300
        entry.servingCount = 2
        await model.updateFood(entry, on: now)
        #expect(abs(model.intake.kilocalories - 171.0) < 0.01)
        #expect(source.savedFoods.count == 2)

        await model.removeFood(entry, on: now)
        #expect(model.intake.kilocalories == 0)
        #expect(source.deletedFoods == [entry.id])
    }

    @Test func trainingDropsUntickedSetsWritesOnceTracksPRsAndHikes() async throws {
        let clock = TestClock(Date(timeIntervalSince1970: 1_765_000_000))
        let source = RecordingHealthSource()
        let vault = HealthVault(store: MemoryBlobStore(), rootKey: try ContentRootKey.generate())
        let exerciseID = ExerciseCatalog.builtIn.first?.id ?? "Barbell_Bench_Press_-_Medium_Grip"
        let hike = ActivityItem(
            id: "hike-42", module: .hiking, kind: .hike, title: "North Ridge",
            start: clock.now.addingTimeInterval(-3600), end: clock.now, seconds: 3200, metres: 5400, climb: 310
        )

        let model = HealthModel(
            vault: vault, book: nil, source: source,
            activities: { _, _ in [hike] },
            defaults: isolatedDefaults(), now: { clock.now }
        )
        await model.load()
        await model.connect([.steps], saves: true)

        // Hikes from Hiking write to Apple Health once and never duplicate across refreshes.
        #expect(source.savedWorkouts.count == 1)
        #expect(source.savedWorkouts.first?.kind == .hiking)
        #expect(source.savedWorkouts.first?.syncID == "totality.hike.hike-42")
        await model.refresh()
        #expect(source.savedWorkouts.count == 1)

        // Routine and baseline workout.
        let routine = Routine(name: "Push", exerciseIDs: [exerciseID], updatedAt: clock.now)
        await model.saveRoutine(routine)
        var first = try #require(await model.startWorkout(routine))
        first.entries[0].sets = [WorkoutSet(kilograms: 80, reps: 8, isDone: true)]
        await model.updateActive(first)
        clock.advance(by: 1800)
        let doneFirst = try #require(await model.finishWorkout())
        #expect(doneFirst.savedToHealth)
        #expect(source.savedWorkouts.count == 2)
        #expect(source.savedWorkouts.last?.syncID == "totality.workout.\(doneFirst.id.uuidString.lowercased())")

        // Next workout pre-populates last time's sets unticked; finish keeps only ticked sets.
        clock.advance(by: 86_400)
        var second = try #require(await model.startWorkout(routine))
        #expect(second.entries.first?.sets.map(\.kilograms) == [80])
        #expect(second.entries.first?.sets.map(\.isDone) == [false])

        let doneSet = WorkoutSet(kilograms: 90, reps: 5, isDone: false)
        let skippedSet = WorkoutSet(kilograms: 100, reps: 1, isDone: false)
        second.entries[0].sets = [doneSet, skippedSet]
        await model.updateActive(second)
        await model.toggleSet(doneSet.id, in: second.entries[0].id)
        #expect(model.restEnds != nil, "ticking a set starts the rest timer")

        clock.advance(by: 1200)
        let doneSecond = try #require(await model.finishWorkout())
        #expect(doneSecond.doneSetCount == 1)
        #expect(doneSecond.entries[0].sets == [WorkoutSet(id: doneSet.id, kilograms: 90, reps: 5, isDone: true)])
        #expect(model.restEnds == nil)
        #expect(model.records(in: doneSecond).map(\.kind) == [.heaviest])

        // Empty (no ticked sets) workout is discarded cleanly instead of stored as finished.
        _ = await model.startWorkout(nil)
        #expect(model.activeWorkout != nil)
        let empty = await model.finishWorkout()
        #expect(empty == nil)
        #expect(model.activeWorkout == nil)
        #expect(model.finishedWorkouts.count == 2)
    }

    @Test func csvExportEscapesSpreadsheetFormulasAndUsesChosenUnits() async throws {
        #expect(HealthModel.csv("=cmd") == "\"'=cmd\"")
        #expect(HealthModel.csv("+1+1") == "\"'+1+1\"")
        #expect(HealthModel.csv("-HYPERLINK") == "\"'-HYPERLINK\"")
        #expect(HealthModel.csv("@SUM(A1)") == "\"'@SUM(A1)\"")
        #expect(HealthModel.csv("-12.5") == "-12.5", "plain numbers stay numeric")
        #expect(HealthModel.csv("Oats, \"rolled\"") == "\"Oats, \"\"rolled\"\"\"")

        let t0 = Date(timeIntervalSince1970: 1_765_000_000)
        let vault = HealthVault(store: MemoryBlobStore(), rootKey: try ContentRootKey.generate())
        let model = HealthModel(vault: vault, book: nil, source: nil, defaults: isolatedDefaults(), now: { t0 })
        await model.load()
        model.units = HealthUnits(mass: .lb, energy: .kcal, length: .inch)

        let dangerFood = FoodItem(id: "custom.x", name: "=IMPORTXML(\"http://x\")", per100g: Nutrients(kilocalories: 100, protein: 5, carbs: 10, fat: 2), source: .custom)
        await model.addFood(dangerFood, grams: 100, serving: nil, count: 1, meal: .lunch, on: t0)

        var w = try #require(await model.startWorkout(nil))
        w.title = "@EvilTitle"
        let exerciseID = ExerciseCatalog.builtIn.first?.id ?? "Barbell_Bench_Press_-_Medium_Grip"
        w.entries = [WorkoutEntry(exerciseID: exerciseID, sets: [WorkoutSet(kilograms: 100, reps: 5, isDone: true)])]
        await model.updateActive(w)
        _ = await model.finishWorkout()

        let files = model.export()
        #expect(files.map(\.name) == ["Health food diary.csv", "Health workouts.csv"])
        #expect(files[0].text.contains("'=IMPORTXML(\"\"http://x\"\")"))
        #expect(files[1].text.contains("'@EvilTitle"))
        #expect(files[1].text.contains("lb,reps"))
    }

    @Test func shareActionsBuildPlainSummaryAndNeverAutoPostOrLeakBodyStats() async throws {
        let t0 = Date(timeIntervalSince1970: 1_765_000_000)
        let vault = HealthVault(store: MemoryBlobStore(), rootKey: try ContentRootKey.generate())
        let model = HealthModel(vault: vault, book: nil, source: nil, defaults: isolatedDefaults(), now: { t0 })
        await model.load()
        model.units = HealthUnits(mass: .kg, energy: .kcal, length: .cm)

        var capturedDraft: PostDraft?
        var capturedRequest: ShareRequest?
        model.onShare = { capturedDraft = $0 }
        model.onSendToChat = { capturedRequest = $0 }

        var w = try #require(await model.startWorkout(nil))
        w.title = "Evening Lift"
        let exerciseID = ExerciseCatalog.builtIn.first?.id ?? "Barbell_Bench_Press_-_Medium_Grip"
        w.entries = [WorkoutEntry(exerciseID: exerciseID, sets: [WorkoutSet(kilograms: 82.5, reps: 8, isDone: true)])]
        await model.updateActive(w)
        let done = try #require(await model.finishWorkout())

        model.shareToSocial(done)
        #expect(capturedDraft?.title == "Evening Lift")
        #expect(capturedDraft?.source.module == .health)
        #expect(capturedDraft?.source.kind == .healthItem)
        #expect(capturedDraft?.body.contains("82.5 kg × 8") == true)

        model.sendInMessages(done)
        #expect(capturedRequest?.link == nil)
        #expect(capturedRequest?.text == model.summary(of: done))
        #expect(capturedRequest?.messageText == model.summary(of: done))
    }
}


extension HealthModelFoodAndTrainingTests {
    @Test func localWorkoutReferenceRejectsOtherHealthItemsAndOtherAccounts() async throws {
        let date = Date()
        let workout = Workout(title: "Evening Lift", startedAt: date, endedAt: date)
        let vault = HealthVault(store: MemoryBlobStore(), rootKey: try .generate())
        try await vault.save(.workout(workout))
        let routine = Routine(name: "Morning Strength", exerciseIDs: [])
        try await vault.save(.routine(routine))
        let model = HealthModel(vault: vault, book: nil, source: nil, defaults: isolatedDefaults())
        let ref = model.ref(for: workout)
        let registry = try ModuleRegistry(handlers: [HealthModule()])
        #expect(registry.handler(for: ref)?.module == .health)
        model.requestWorkout(ref)
        #expect(model.takeRequestedWorkout() == nil && model.requestedWorkout == workout.id)
        await model.load()
        #expect(model.takeRequestedWorkout() == workout)
        let wrongSubtype = ContentRef(module: .health, kind: .healthItem, id: routine.id,
                                      keyRef: .crk(objectID: routine.id), preview: .init(title: routine.name))
        model.requestWorkout(wrongSubtype)
        #expect(model.takeRequestedWorkout() == nil)
        let replay = ContentRef(module: .health, kind: .healthItem, id: workout.id, keyRef: .plain, preview: ref.preview)
        model.requestWorkout(replay)
        #expect(model.requestedWorkout == nil)

        let otherVault = HealthVault(store: MemoryBlobStore(), rootKey: try .generate())
        let other = HealthModel(vault: otherVault, book: nil, source: nil, defaults: isolatedDefaults())
        await other.load()
        other.requestWorkout(ref)
        #expect(other.takeRequestedWorkout() == nil)
        await model.delete(workout)
        model.requestWorkout(ref)
        #expect(model.takeRequestedWorkout() == nil)
    }
}

struct HikeInHealthTests {
    @Test func aHikeIsInAppleHealthOnlyOnceWritten() async throws {
        let vault = HealthVault(store: MemoryBlobStore(), rootKey: try .generate())
        let module = HealthModule(vault: vault)
        #expect(await !module.hasSaved(activity: "a"))
        try await vault.save(.library(HealthLibrary(savedHikes: ["a"])))
        #expect(await module.hasSaved(activity: "a"))
        #expect(await !module.hasSaved(activity: "b"))
    }
}
