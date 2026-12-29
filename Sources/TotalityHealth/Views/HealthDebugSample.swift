#if DEBUG
import Foundation
import TotalityUI

extension HealthModel {
    /// Seeds the approved mockup's sample Health ring (`760 left`, `6,204 steps`) in memory only.
    public func applyDebugSample() {
        let now = Date()
        let key = FoodDay.key(for: now)
        let meal = FoodItem(
            id: "custom.sample-lunch",
            name: "Grain bowl",
            per100g: Nutrients(kilocalories: 1_240, protein: 90, carbs: 140, fat: 35),
            source: .custom
        )
        let entry = FoodEntry(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000601")!,
            meal: .lunch,
            food: meal,
            grams: 100,
            loggedAt: now
        )
        day = HealthDay(date: now, steps: 6_204, activeKilocalories: 420)
        settings.goals.kilocalories = 2_000
        contents.days = [key: FoodDay(day: key, entries: [entry], updatedAt: now)]
        reading = .loaded
        phase = .ready
    }
}
#endif
