import TotalityUI
import Foundation
import Testing
import TotalityCore
@testable import TotalityHealth

final class MemoryBlobStore: BlobStore, @unchecked Sendable {
    private let lock = NSLock()
    private var blobs: [String: Data] = [:]

    func read(_ name: String) throws -> Data? { lock.withLock { blobs[name] } }
    func write(_ data: Data, as name: String) throws { lock.withLock { blobs[name] = data } }
    func delete(_ name: String) throws { _ = lock.withLock { blobs.removeValue(forKey: name) } }
    func names() throws -> [String] { lock.withLock { Array(blobs.keys) } }
    func exists(_ name: String) throws -> Bool { lock.withLock { blobs[name] != nil } }
    var all: [String: Data] { lock.withLock { blobs } }
}

final class FakeHealth: HealthReading, @unchecked Sendable {
    private let lock = NSLock()
    var isAvailable = true
    var failsAccess = false
    var failsRead = false
    var answer = HealthDay(date: Date(timeIntervalSince1970: 0), steps: 8412, activeKilocalories: 486, restingHeartRate: 58)
    private var asked: [Set<HealthReadKind>] = []
    var requests: [Set<HealthReadKind>] { lock.withLock { asked } }

    func requestAccess(_ kinds: Set<HealthReadKind>) async throws {
        lock.withLock { asked.append(kinds) }
        if failsAccess { throw HealthError.failed }
    }

    func day(_ now: Date) async throws -> HealthDay {
        if failsRead { throw HealthError.failed }
        return answer
    }
}

private func freshDefaults() -> UserDefaults {
    let name = "health-tests-\(UUID().uuidString)"
    return UserDefaults(suiteName: name)!
}

@Suite struct HealthUnitsTests {
    @Test func unitsFollowTheRegion() {
        #expect(HealthUnits(locale: Locale(identifier: "en_US")) == HealthUnits(mass: .lb, energy: .kcal, length: .inch))
        #expect(HealthUnits(locale: Locale(identifier: "en_GB")) == HealthUnits(mass: .kg, energy: .kcal, length: .cm))
        #expect(HealthUnits(locale: Locale(identifier: "de_DE")) == HealthUnits(mass: .kg, energy: .kcal, length: .cm))
        #expect(HealthUnits(locale: Locale(identifier: "en_AU")).energy == .kJ)
    }

    @Test func conversionsRoundTrip() {
        let us = HealthUnits(mass: .lb, energy: .kJ, length: .inch)
        #expect(us.massValue(80.7) == 177.9)
        #expect(abs(us.kilograms(from: 177.9) - 80.7) < 0.05)
        #expect(us.energyValue(2450) == 10251)
        #expect(abs(us.kilocalories(from: 10251) - 2450) < 0.5)
        #expect(us.height(178) == "5 ft 10 in")
        #expect(HealthUnits(mass: .kg, energy: .kcal, length: .cm).height(178) == "178 cm")
    }

    @Test func theChoiceIsKept() {
        let defaults = freshDefaults()
        let choice = HealthUnits(mass: .lb, energy: .kJ, length: .cm)
        choice.store(in: defaults)
        #expect(HealthUnits.stored(in: defaults, locale: Locale(identifier: "de_DE")) == choice)
    }
}

@Suite struct GoalCalculatorTests {
    let body = BodyDetails(kilograms: 80, centimetres: 180, age: 30, formula: .male, activity: .moderate, aim: .keep)

    @Test func mifflinStJeor() {
        // 10 × 80 + 6.25 × 180 − 5 × 30 + 5 = 1780
        #expect(GoalCalculator.resting(body) == 1780)
        var female = body
        female.formula = .female
        #expect(GoalCalculator.resting(female) == 1614)
        #expect(abs(GoalCalculator.maintenance(body) - 2759) < 0.01)
    }

    @Test func goalsAddUpToTheEnergy() {
        let goals = GoalCalculator.goals(for: body)
        #expect(goals.kilocalories == 2760)
        #expect(goals.protein == 128, "1.6 g per kg to keep weight")
        #expect(goals.fat == 77)
        let fromMacros = goals.protein * 4 + goals.carbs * 4 + goals.fat * 9
        #expect(abs(fromMacros - goals.kilocalories) < 10)
    }

    @Test func losingNeverGoesBelowTheFloor() {
        let small = BodyDetails(kilograms: 45, centimetres: 150, age: 70, formula: .female, activity: .little, aim: .lose)
        #expect(GoalCalculator.goals(for: small).kilocalories == 1200)
        var losing = body
        losing.aim = .lose
        #expect(GoalCalculator.goals(for: losing).kilocalories == 2260)
        #expect(GoalCalculator.goals(for: losing).protein == 160)
    }

    @Test func goalsSetByHandStayInRange() {
        let wild = HealthGoals(kilocalories: 20000, protein: -5, carbs: 900, fat: 50, steps: 1)
        #expect(wild.clamped == HealthGoals(kilocalories: 6000, protein: 0, carbs: 600, fat: 50, steps: 1000))
    }

    @Test func nonsenseDetailsAreRefused() {
        var child = body
        child.age = 8
        #expect(!child.isSensible)
        #expect(body.isSensible)
    }

    @Test func sleepOverlapsCountOnce() {
        let t = Date(timeIntervalSince1970: 0)
        let covered = HealthSleep.covered([(t, t + 3600), (t + 1800, t + 5400), (t + 7200, t + 9000)])
        #expect(covered == 5400 + 1800)
    }
}

@MainActor
@Suite struct HealthModelTests {
    private func model(_ source: FakeHealth? = FakeHealth(), defaults: UserDefaults = freshDefaults()) -> (HealthModel, HealthBook) {
        let book = HealthBook(store: MemoryBlobStore(), rootKey: try! ContentRootKey.generate())
        return (HealthModel(book: book, source: source, defaults: defaults), book)
    }

    @Test func savedHomeExcludesAppleHealthReadings() async {
        let (health, _) = model()
        await health.load()
        await health.connect([.steps, .sleep])
        let before = health.storedHomeGlance
        health.day = HealthDay(date: .now, steps: 6204, sleep: HealthSleep(asleep: 25200, start: .now, end: .now))
        #expect(health.glance?.lines.count == 2)
        #expect(health.storedHomeGlance == before)
        #expect(health.storedHomeGlance?.isQuiet == true)
    }

    @Test func homeCanOpenBeforeAppleHealthResponds() async {
        let defaults = freshDefaults()
        let (first, _) = model(defaults: defaults)
        await first.connect([.steps])
        let (restored, _) = model(defaults: defaults)
        await restored.loadStoredForHome()
        #expect(restored.phase == .ready)
        #expect(restored.day == nil)
        await restored.refresh()
        #expect(restored.day?.steps == 8412)
    }

    @Test func nothingIsReadUntilConnected() async {
        let source = FakeHealth()
        let (model, _) = model(source)
        await model.load()
        #expect(model.phase == .ready)
        #expect(model.day == nil)
        #expect(model.glance == ModuleGlance(lines: ["Connect Apple Health"], isQuiet: true))
        await model.connect([.steps, .sleep])
        #expect(source.requests == [[.steps, .sleep]])
        #expect(model.connected)
        #expect(model.day?.steps == 8412)
        #expect(model.glance?.lines.first == "8,412 steps")
    }

    @Test func connectionAndChoicesAreRemembered() async {
        let defaults = freshDefaults()
        let (first, _) = model(defaults: defaults)
        await first.connect([.steps])
        let (second, _) = model(defaults: defaults)
        #expect(second.connected)
        #expect(second.chosen == [.steps])
    }

    @Test func aFailedReadKeepsTheScreenUp() async {
        let source = FakeHealth()
        let (model, _) = model(source)
        await model.load()
        await model.connect(Set(HealthReadKind.allCases))
        source.failsRead = true
        await model.refresh()
        #expect(model.reading == .failed)
        #expect(model.day?.steps == 8412, "the last numbers stay")
    }

    @Test func noAppleHealthSaysSo() async {
        let source = FakeHealth()
        source.isAvailable = false
        let (model, _) = model(source)
        await model.load()
        await model.connect([.steps])
        #expect(!model.connected)
        #expect(model.notice != nil)
        #expect(source.requests.isEmpty)
    }

    @Test @MainActor func aDeletedDiaryEntryIsKeptUntilTheUndoIsOver() async throws {
        let store = MemoryBlobStore()
        let key = try ContentRootKey.generate()
        let model = HealthModel(vault: HealthVault(store: store, rootKey: key), book: HealthBook(store: store, rootKey: key), source: nil, defaults: freshDefaults())
        model.held = HeldDeletions("test.entry.\(UUID())", wait: .seconds(60))
        model.wireHeld()
        await model.load()
        let food = FoodItem(id: "oats", name: "Oats", per100g: Nutrients(kilocalories: 380), source: .custom)
        let date = Date()
        await model.addFood(food, grams: 40, serving: nil, count: 1, meal: .breakfast, on: date)
        let entry = try #require(model.foodDay(for: date).entries.first)
        model.removeFoodWithUndo(entry, on: date)
        #expect(model.foodDay(for: date).entries.isEmpty)
        // Adding another meanwhile mustn't write the hidden one away.
        await model.addFood(food, grams: 50, serving: nil, count: 1, meal: .lunch, on: date)
        model.held.undo()
        #expect(model.foodDay(for: date).entries.count == 2)
        model.removeFoodWithUndo(entry, on: date)
        await model.held.finish()
        #expect(model.foodDay(for: date).entries.map(\.meal) == [.lunch])
        #expect(model.storedFoodDay(for: date).removed.contains(entry.id))
    }

    @Test func goalsAreSavedSealed() async throws {
        let store = MemoryBlobStore()
        let key = try ContentRootKey.generate()
        let model = HealthModel(book: HealthBook(store: store, rootKey: key), source: nil, defaults: freshDefaults())
        await model.load()
        #expect(!model.settings.goalsSet)
        let body = BodyDetails(kilograms: 80, centimetres: 180, age: 30, formula: .male, activity: .moderate, aim: .keep)
        await model.setGoals(GoalCalculator.goals(for: body), body: body)
        let again = HealthModel(book: HealthBook(store: store, rootKey: key), source: nil, defaults: freshDefaults())
        await again.load()
        #expect(again.settings.goalsSet)
        #expect(again.goals.kilocalories == 2760)
        #expect(again.settings.body == body)
        for blob in store.all.values {
            #expect(!String(decoding: blob, as: UTF8.self).contains("2760"))
        }
    }

    @Test func aClosedBookRefusesWrites() async {
        let (model, book) = model()
        await model.load()
        await book.close()
        await model.setGoals(.starting)
        #expect(model.notice != nil)
        #expect(!model.settings.goalsSet)
    }
}
