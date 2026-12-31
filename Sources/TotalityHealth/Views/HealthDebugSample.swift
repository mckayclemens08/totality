#if DEBUG
import Foundation
import TotalityUI

extension HealthModel {
    /// Seeds the approved mockup's sample day in memory only: nothing is read, saved or sent.
    public func applyDebugSample(at page: String? = nil) {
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
        if page == "food" || page == "addfood" { tab = .food }
        debugRoute = page
    }
}
#endif
