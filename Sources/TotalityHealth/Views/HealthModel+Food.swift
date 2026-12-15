import Foundation
import TotalityCore

/// The food diary (issue 304, screens 4a and 4b).
extension HealthModel {
    public func foodDay(for date: Date) -> FoodDay {
        let key = FoodDay.key(for: date)
        return contents.days[key] ?? FoodDay(day: key)
    }

    /// Foods eaten lately, newest first, one of each, for the Add sheet.
    public var recentFoods: [FoodItem] {
        var seen = Set<String>()
        return contents.days.values
            .flatMap(\.entries)
            .sorted { $0.loggedAt > $1.loggedAt }
            .map(\.food)
            .filter { seen.insert($0.id).inserted }
            .prefix(12)
            .map { $0 }
    }

    public var savedFoods: [FoodItem] { contents.library.foods }

    /// Searches the food databases through Totality's server. Throws `FoodLookupError` for the sheet to show.
    public func searchFoods(_ query: String) async throws -> [FoodItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let own = savedFoods.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
        guard let foods else {
            if own.isEmpty { throw FoodLookupError.unavailable }
            return own
        }
        let found = try await foods.search(trimmed)
        let ownIDs = Set(own.map(\.id))
        return own + found.filter { !ownIDs.contains($0.id) }
    }

    public func lookUpBarcode(_ code: String) async throws -> FoodItem? {
        guard let foods else { throw FoodLookupError.unavailable }
        return try await foods.barcode(code)
    }

    /// Adds what was eaten to the day it was eaten.
    public func addFood(_ food: FoodItem, grams: Double, serving: Serving?, count: Double, meal: Meal, on date: Date) async {
        guard grams > 0 else { return }
        let stamp = now()
        let loggedAt = Calendar.current.isDate(date, inSameDayAs: stamp) ? stamp : Calendar.current.date(
            bySettingHour: Self.mealHour(meal), minute: 0, second: 0, of: date
        ) ?? date
        let entry = FoodEntry(meal: meal, food: food, grams: grams, serving: serving, servingCount: count, loggedAt: loggedAt, updatedAt: stamp)
        var day = foodDay(for: date)
        day.entries.append(entry)
        day.updatedAt = stamp
        await keepDay(day)
        await writeFood(entry)
    }

    public func updateFood(_ entry: FoodEntry, on date: Date) async {
        var day = foodDay(for: date)
        guard let index = day.entries.firstIndex(where: { $0.id == entry.id }) else { return }
        var changed = entry
        changed.updatedAt = now()
        day.entries[index] = changed
        day.updatedAt = changed.updatedAt
        await keepDay(day)
        await writeFood(changed)
    }

    public func removeFood(_ entry: FoodEntry, on date: Date) async {
        var day = foodDay(for: date)
        day.entries.removeAll { $0.id == entry.id }
        day.removed.insert(entry.id)
        day.updatedAt = now()
        await keepDay(day)
        if savesToHealth, connected { try? await source?.deleteFood(entry.id) }
    }

    /// Keeps a food of the person's own, for searching and adding again.
    public func saveFood(_ food: FoodItem) async {
        var library = contents.library
        library.foods.removeAll { $0.id == food.id }
        library.foods.insert(food, at: 0)
        if await keep(.library(library)) { contents.library = library }
    }

    public func forgetFood(_ food: FoodItem) async {
        var library = contents.library
        library.foods.removeAll { $0.id == food.id }
        library.removed.insert(food.id)
        if await keep(.library(library)) { contents.library = library }
    }

    func keepDay(_ day: FoodDay) async {
        if await keep(.foodDay(day)) { contents.days[day.day] = day }
        await planGoalReminders()
    }

    private func writeFood(_ entry: FoodEntry) async {
        guard savesToHealth, connected, let source else { return }
        do {
            try await source.saveFood(entry.id, nutrients: entry.nutrients, at: entry.loggedAt, version: Int(entry.updatedAt.timeIntervalSince1970))
        } catch {
            notice = "Saved here, but Apple Health didn't take it."
        }
    }

    static func mealHour(_ meal: Meal) -> Int {
        switch meal {
        case .breakfast: 8
        case .lunch: 12
        case .dinner: 18
        case .snacks: 15
        }
    }
}
