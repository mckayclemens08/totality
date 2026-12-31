import Foundation
import Testing
import TotalityCore
@testable import TotalityHealth

/// An Apple Health that can refuse a write, and records what it was given.
private final class DiaryHealth: HealthReading, @unchecked Sendable {
    private let lock = NSLock()
    var isAvailable = true
    var refusesWrites = false
    private var _foods: [(id: UUID, version: Int)] = []
    private var _deleted: [UUID] = []
    private var _workouts: [HealthWorkoutRecord] = []
    var foods: [(id: UUID, version: Int)] { lock.withLock { _foods } }
    var deleted: [UUID] { lock.withLock { _deleted } }
    var workouts: [HealthWorkoutRecord] { lock.withLock { _workouts } }

    func requestAccess(_ kinds: Set<HealthReadKind>) async throws {}
    func day(_ now: Date) async throws -> HealthDay {
        HealthDay(
            date: now, steps: 31_337, activeKilocalories: 4_242, sleep: HealthSleep(asleep: 27_271, start: now, end: now),
            restingHeartRate: 47, restingAverage: 49, kilograms: 77.77, weighedAt: now
        )
    }
    func weights(since start: Date) async throws -> [WeighIn] { [WeighIn(date: start, kilograms: 77.77)] }
    func save(_ workout: HealthWorkoutRecord) async throws { lock.withLock { _workouts.append(workout) } }
    func saveFood(_ id: UUID, nutrients: Nutrients, at date: Date, version: Int) async throws {
        if refusesWrites { throw HealthError.failed }
        lock.withLock { _foods.append((id, version)) }
    }
    func deleteFood(_ id: UUID) async throws { lock.withLock { _deleted.append(id) } }
}

private let oats = FoodItem(id: "usda.1", name: "Oats", per100g: Nutrients(kilocalories: 380, protein: 13, carbs: 66, fat: 7), source: .usda)
private let granola = FoodItem(id: "custom.granola", name: "Granola", per100g: Nutrients(kilocalories: 450, protein: 10, carbs: 60, fat: 18), source: .custom)

@MainActor @Suite struct HealthDiaryTests {
    private func defaults() -> UserDefaults { UserDefaults(suiteName: "health-diary-\(UUID().uuidString)")! }

    private func make(_ source: DiaryHealth, defaults: UserDefaults, activities: [ActivityItem] = []) async throws -> (HealthModel, HealthVault) {
        let vault = HealthVault(store: MemoryBlobStore(), rootKey: try .generate())
        let model = HealthModel(vault: vault, book: nil, source: source, activities: { _, _ in activities }, defaults: defaults)
        await model.load()
        return (model, vault)
    }

    private var now: Date { Date() }

    @Test func nothingReadFromAppleHealthEntersASyncedRecord() async throws {
        let source = DiaryHealth()
        let (model, vault) = try await make(source, defaults: defaults())
        await model.connect(Set(HealthReadKind.allCases), saves: true)
        #expect(model.day?.kilograms == 77.77)
        // The calculator never starts from the Apple Health weight, since its details are synced.
        #expect(model.calculatorStart == nil)
        await model.addFood(oats, grams: 50, serving: nil, count: 1, meal: .breakfast, on: now)
        await model.saveFood(granola)
        await model.setGoals(HealthGoals(kilocalories: 2000, protein: 100, carbs: 200, fat: 60, steps: 9000))
        await model.refresh()
        let kept = try await vault.everything()
        var text = ""
        let encoder = JSONEncoder()
        for day in kept.days.values { text += String(decoding: try encoder.encode(day), as: UTF8.self) }
        text += String(decoding: try encoder.encode(kept.library), as: UTF8.self)
        text += String(decoding: try encoder.encode(kept.settings), as: UTF8.self)
        text += String(decoding: try encoder.encode(kept.workouts), as: UTF8.self)
        for read in ["31337", "4242", "27271", "77.77"] { #expect(!text.contains(read), "\(read) was kept") }
    }

    @Test func aFoodIsWrittenOnceHoweverOftenAndDeletingItFollows() async throws {
        let source = DiaryHealth()
        let (model, _) = try await make(source, defaults: defaults())
        await model.connect(Set(HealthReadKind.allCases), saves: true)
        source.refusesWrites = true
        await model.addFood(oats, grams: 50, serving: nil, count: 1, meal: .breakfast, on: now)
        #expect(model.notice == nil)
        #expect(source.foods.isEmpty)
        source.refusesWrites = false
        await model.refresh()
        await model.refresh()
        try await model.reloadStored()
        await model.refresh()
        let entry = try #require(model.foodDay(for: now).entries.first)
        #expect(source.foods.map(\.id) == [entry.id])
        var changed = entry
        changed.grams = 80
        await model.updateFood(changed, on: now)
        // The same sample, replaced: same ID, newer version.
        #expect(source.foods.map(\.id) == [entry.id, entry.id])
        #expect(source.foods[1].version > source.foods[0].version)
        await model.removeFood(entry, on: now)
        await model.refresh()
        #expect(source.deleted == [entry.id])
    }

    @Test func aDeletionFromAnotherDeviceFollowsOnce() async throws {
        let source = DiaryHealth()
        let (model, vault) = try await make(source, defaults: defaults())
        await model.connect(Set(HealthReadKind.allCases), saves: true)
        let gone = UUID()
        let key = FoodDay.key(for: now)
        try await vault.save(.foodDay(FoodDay(day: key, removed: [gone], updatedAt: now)))
        try await model.reloadStored()
        await model.refresh()
        await model.refresh()
        #expect(source.deleted == [gone])
    }

    @Test func aHikeMakesOneWorkoutAndEachSwitchIsItsOwn() async throws {
        let source = DiaryHealth()
        let hike = ActivityItem(id: "ridge", module: .hiking, kind: .hike, title: "Ridge", start: Date().addingTimeInterval(-3600), end: Date(), seconds: 3600, metres: 4000, climb: 100)
        let store = defaults()
        let (model, _) = try await make(source, defaults: store, activities: [hike])
        await model.connect(Set(HealthReadKind.allCases), saving: [.hikes])
        await model.refresh()
        await model.refresh()
        #expect(source.workouts.map(\.syncID) == ["totality.hike.ridge"])
        await model.addFood(oats, grams: 50, serving: nil, count: 1, meal: .lunch, on: now)
        #expect(source.foods.isEmpty)
        #expect(HealthSaveKind.stored(in: store) == [.hikes])
    }

    @Test func theOldSingleSwitchOffStaysOff() {
        let store = defaults()
        #expect(HealthSaveKind.stored(in: store) == Set(HealthSaveKind.allCases))
        store.set(false, forKey: "health.writes")
        #expect(HealthSaveKind.stored(in: store).isEmpty)
    }

    @Test func aKindTurnedOffIsNoLongerShownAndStaysOff() async throws {
        let store = defaults()
        let (model, _) = try await make(DiaryHealth(), defaults: store)
        await model.connect(Set(HealthReadKind.allCases), saves: false)
        for kind in HealthReadKind.allCases { await model.setReading(kind, false) }
        #expect(model.day?.steps == nil && model.day?.kilograms == nil && model.weighIns.isEmpty)
        let (again, _) = try await make(DiaryHealth(), defaults: store)
        #expect(again.chosen.isEmpty)
    }

    @Test func yesterdaysMealAndAFoodEatenBeforeAreAddedWithoutANetwork() async throws {
        let (model, _) = try await make(DiaryHealth(), defaults: defaults())
        let yesterday = try #require(Calendar.current.date(byAdding: .day, value: -1, to: now))
        await model.addFood(oats, grams: 40, serving: nil, count: 1, meal: .breakfast, on: yesterday)
        #expect(model.yesterdayEntries(.breakfast, before: now).count == 1)
        await model.copyYesterday(.breakfast, on: now)
        #expect(model.foodDay(for: now).entries(in: .breakfast).map(\.grams) == [40])
        #expect(model.yesterdayEntries(.breakfast, before: now).isEmpty)
        let recent = try #require(model.recentEntries.first)
        await model.addAgain(recent, meal: .lunch, on: now)
        #expect(model.foodDay(for: now).entries(in: .lunch).map(\.grams) == [40])
    }

    @Test func aDeletedFoodLeavesRecentsAfterUndoRunsOutAndMealsStay() async throws {
        let (model, _) = try await make(DiaryHealth(), defaults: defaults())
        await model.saveFood(granola)
        await model.addFood(granola, grams: 60, serving: nil, count: 1, meal: .breakfast, on: now)
        await model.requestForget(granola, after: .seconds(60))
        #expect(model.savedFoods.isEmpty && model.recentFoods.isEmpty)
        model.undoForget()
        #expect(model.savedFoods == [granola] && model.recentFoods == [granola])
        await model.requestForget(granola, after: .seconds(60))
        await model.commitForget()
        #expect(model.savedFoods.isEmpty && model.recentFoods.isEmpty)
        #expect(model.foodDay(for: now).entries.map(\.food.id) == [granola.id])
    }

    @Test func oneFoodReminderAtTheChosenTimeAndNoneOnceMet() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let morning = Date(timeIntervalSince1970: 1_765_000_000 - 1_765_000_000.truncatingRemainder(dividingBy: 86_400) + 9 * 3600)
        let goals = HealthGoals(kilocalories: 2000, protein: 100, carbs: 0, fat: 0, steps: 9000)
        func plan(_ intake: HealthIntake) -> [HealthReminders.Planned] {
            HealthReminders.plan(
                goals: goals, intake: intake, steps: nil, trainedToday: true, allowed: { _ in true },
                now: morning, calendar: calendar, evening: 19 * 60
            )
        }
        let due = plan(HealthIntake(kilocalories: 1500, protein: 40))
        #expect(due.map(\.key) == ["calories"])
        #expect(due.first?.at == morning.addingTimeInterval(10 * 3600))
        #expect(plan(HealthIntake(kilocalories: 2000, protein: 100)).isEmpty)
    }

    @Test func theCalculatorsSumAddsUpAndKeepsTheFloor() {
        let body = BodyDetails(kilograms: 76, centimetres: 180, age: 31, formula: .male, activity: .little, aim: .lose)
        let working = GoalCalculator.working(for: body)
        #expect(!working.raised)
        #expect(working.resting + working.moving + working.change == working.total)
        let small = BodyDetails(kilograms: 40, centimetres: 150, age: 70, formula: .female, activity: .little, aim: .lose)
        let floored = GoalCalculator.working(for: small)
        #expect(floored.raised && floored.total == GoalCalculator.floor(small))
        #expect(GoalCalculatorView.math(floored, units: HealthUnits(locale: Locale(identifier: "en_US"))).contains("the least we suggest"))
    }
}
