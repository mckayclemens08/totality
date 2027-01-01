#if DEBUG
import Foundation
import TotalityCore
import TotalityUI

extension HealthModel {
    /// Seeds the approved mockup's sample day in memory only: nothing is read, saved or sent.
    public func applyDebugSample(at page: String? = nil) {
        isDebugSample = true
        let now = Date()
        let calendar = Calendar.current
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now) ?? now
        func entry(_ id: Int, _ meal: Meal, _ name: String, _ serving: String, _ energy: Double, _ protein: Double, _ carbs: Double, _ fat: Double, at date: Date, custom: Bool = false) -> FoodEntry {
            let portion = Serving(name: serving, grams: 100)
            let food = FoodItem(
                id: "custom.sample-\(name)", name: name,
                per100g: Nutrients(kilocalories: energy, protein: protein, carbs: carbs, fat: fat),
                servings: [portion], source: custom ? .custom : .usda
            )
            return FoodEntry(
                id: UUID(uuidString: "00000000-0000-0000-0000-\(String(format: "%012d", id))") ?? UUID(),
                meal: meal, food: food, grams: 100, serving: portion, loggedAt: date
            )
        }
        let today = [
            entry(601, .breakfast, "Oatmeal with walnuts", "1 bowl", 380, 12, 45, 18, at: now),
            entry(602, .breakfast, "Coffee, milk", "12 oz", 40, 2, 4, 2, at: now),
            entry(603, .lunch, "Turkey sandwich", "Homemade", 725, 47, 66, 28, at: now, custom: true),
            entry(604, .lunch, "Apple", "1 medium", 95, 1, 25, 0, at: now),
        ]
        let before = [entry(605, .breakfast, "Yogurt, plain", "6 oz", 165, 9, 12, 8, at: yesterday)]
        let key = FoodDay.key(for: now), lastKey = FoodDay.key(for: yesterday)
        day = HealthDay(
            date: now, steps: 6_204, activeKilocalories: 420,
            sleep: HealthSleep(asleep: 7 * 3600 + 12 * 60, start: now.addingTimeInterval(-9 * 3600), end: now.addingTimeInterval(-1.5 * 3600)),
            restingHeartRate: 58, kilograms: 76.2
        )
        settings.goals.kilocalories = 2_000
        settings.goalsSet = true
        settings.body = BodyDetails(kilograms: 76.2, centimetres: 180.3, age: 31, formula: .male, activity: .little, aim: .keep)
        contents.days = [
            key: FoodDay(day: key, entries: today, updatedAt: now),
            lastKey: FoodDay(day: lastKey, entries: before, updatedAt: yesterday),
        ]
        connected = true
        reading = .loaded
        phase = .ready
        applyTrainingSample(at: page, now: now, calendar: calendar)
        if page == "food" || page == "addfood" { tab = .food }
        debugRoute = page
    }

    /// First time, loading and couldn't load, over the sample. Offline is the sample under the offline line.
    public func applyDebugState(_ state: String) {
        switch state {
        case "empty":
            contents = HealthContents()
            settings = HealthSettings()
            day = nil
            connected = false
            reading = .idle
        case "failed": reading = .failed
        case "loading": phase = .loading
        default: break
        }
    }

    /// Invented training: two routines, last week's Push day, a hike, weigh-ins and, on the workout page,
    /// a workout in progress with two sets done.
    private func applyTrainingSample(at page: String?, now: Date, calendar: Calendar) {
        func ago(_ days: Int) -> Date { calendar.date(byAdding: .day, value: -days, to: now) ?? now }
        func pounds(_ value: Double) -> Double { value * 0.45359237 }
        let names = [
            "Barbell Bench Press - Medium Grip", "Standing Military Press", "Dips - Triceps Version",
            "Incline Dumbbell Press", "Triceps Pushdown", "Side Lateral Raise",
        ]
        let ids = names.compactMap { name in ExerciseCatalog.builtIn.first { $0.name == name }?.id }
        let legs = ExerciseCatalog.builtIn.filter { $0.muscle == .quadriceps }.prefix(5).map(\.id)
        let push = Routine(name: "Push day", exerciseIDs: ids)
        contents.routines = [push, Routine(name: "Legs", exerciseIDs: Array(legs))]
        func sets(_ values: [(Double, Int)], done: Int) -> [WorkoutSet] {
            values.enumerated().map { WorkoutSet(kilograms: pounds($0.element.0), reps: $0.element.1, isDone: $0.offset < done) }
        }
        func history(_ days: Int, _ top: Double) -> Workout {
            // Today's is already over, so this week has a bar.
            let start = ago(days).addingTimeInterval(-2 * 3600)
            return Workout(
                title: "Push day", routineID: push.id, startedAt: start, endedAt: start.addingTimeInterval(52 * 60),
                entries: ids.prefix(3).map { WorkoutEntry(exerciseID: $0, sets: sets([(135, 8), (top, 8), (top, 6)], done: 3)) }
            )
        }
        contents.workouts = [history(0, 150), history(7, 145), history(14, 140), history(21, 135), history(28, 130)]
        if page == "workout", ids.count >= 3 {
            let current = Workout(title: "Push day", routineID: push.id, startedAt: now.addingTimeInterval(-24 * 60), entries: [
                WorkoutEntry(exerciseID: ids[0], sets: sets([(135, 8), (145, 7), (145, 6)], done: 2)),
                WorkoutEntry(exerciseID: ids[1], sets: sets([(95, 8), (95, 8), (95, 8)], done: 0)),
                WorkoutEntry(exerciseID: ids[2], sets: sets([(0, 10), (0, 10), (0, 8)], done: 0)),
            ])
            contents.workouts.insert(current, at: 0)
            restEnds = now.addingTimeInterval(72)
            restRings = true
        }
        activities = [ActivityItem(id: "sample-hike", module: .hiking, kind: .hike, title: "Lake Blanche", start: ago(6), end: ago(6).addingTimeInterval(238 * 60), seconds: 238 * 60, metres: 11_000, climb: 760)]
        weighIns = (0..<12).map { WeighIn(date: ago((11 - $0) * 7), kilograms: pounds(174 - Double($0) * 0.55 + ($0 % 3 == 0 ? 0.6 : 0))) }
        if ["training", "workout", "exercises", "howto"].contains(page ?? "") { tab = .training }
        if page == "progress" { tab = .progress }
    }
}
#endif
