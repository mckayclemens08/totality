import TotalityUI
import Foundation
import TotalityCore

/// The food diary (issue 304, screens 4a and 4b).
extension HealthModel {
    public func foodDay(for date: Date) -> FoodDay {
        let key = FoodDay.key(for: date)
        var day = storedFoodDay(for: date)
        day.entries.removeAll { held.hides(Self.heldKey($0, day.day)) }
        return day
    }

    /// The day as it's kept, an entry waiting out its Undo included. Writing starts from this one.
    func storedFoodDay(for date: Date) -> FoodDay {
        let key = FoodDay.key(for: date)
        return contents.days[key] ?? FoodDay(day: key)
    }

    static func heldKey(_ entry: FoodEntry, _ day: String) -> String { "\(day)/\(entry.id.uuidString)" }

    public func removeFoodWithUndo(_ entry: FoodEntry, on date: Date) {
        held.hold(Self.heldKey(entry, FoodDay.key(for: date)), said: "Deleted “\(entry.food.name)”")
    }

    func wireHeld() {
        held.delete = { [weak self] key in
            guard let self, phase == .ready else { return false }
            let parts = key.split(separator: "/").map(String.init)
            guard parts.count == 2, var day = contents.days[parts[0]],
                  let entry = day.entries.first(where: { $0.id.uuidString == parts[1] }) else { return true }
            day.entries.removeAll { $0.id == entry.id }
            day.removed.insert(entry.id)
            day.updatedAt = now()
            guard await keep(.foodDay(day)) else { return false }
            contents.days[day.day] = day
            await planGoalReminders()
            await deleteRemovedFoods()
            return true
        }
    }

    /// The latest time each food was eaten, newest first, for the Add sheet. A food of the person's own that
    /// was deleted isn't offered again; the meals it was in are untouched.
    public var recentEntries: [FoodEntry] {
        var seen = contents.library.removed
        if let id = forgetting?.food.id { seen.insert(id) }
        return contents.days.values
            .flatMap(\.entries)
            .sorted { $0.loggedAt > $1.loggedAt }
            .filter { seen.insert($0.food.id).inserted }
            .prefix(12)
            .map { $0 }
    }

    public var recentFoods: [FoodItem] { recentEntries.map(\.food) }

    public var savedFoods: [FoodItem] { contents.library.foods.filter { $0.id != forgetting?.food.id } }

    /// Logs a food again, in the amount it was last eaten.
    public func addAgain(_ entry: FoodEntry, meal: Meal, on date: Date) async {
        await addFood(entry.food, grams: entry.grams, serving: entry.serving, count: entry.servingCount, meal: meal, on: date)
    }

    /// What this meal held the day before that isn't in it yet.
    public func yesterdayEntries(_ meal: Meal, before date: Date) -> [FoodEntry] {
        guard let previous = Calendar.current.date(byAdding: .day, value: -1, to: date) else { return [] }
        let have = Set(foodDay(for: date).entries(in: meal).map(\.food.id))
        return foodDay(for: previous).entries(in: meal).filter { !have.contains($0.food.id) }
    }

    public func copyYesterday(_ meal: Meal, on date: Date) async {
        for entry in yesterdayEntries(meal, before: date) { await addAgain(entry, meal: meal, on: date) }
    }

    /// Deletes a food of the person's own after five seconds, unless Undo is pressed.
    public func requestForget(_ food: FoodItem, after wait: Duration = .seconds(NoticeDuration.undo)) async {
        await commitForget()
        forgetting = (food, now().addingTimeInterval(NoticeDuration.undo))
        forgetTask = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            await self?.commitForget()
        }
    }

    public func undoForget() {
        forgetTask?.cancel()
        forgetting = nil
    }

    func commitForget() async {
        guard let food = forgetting?.food else { return }
        forgetTask?.cancel()
        await forgetFood(food)
        forgetting = nil
    }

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
        var day = storedFoodDay(for: date)
        day.entries.append(entry)
        day.updatedAt = stamp
        await keepDay(day)
        await writeFood(entry)
    }

    public func updateFood(_ entry: FoodEntry, on date: Date) async {
        var day = storedFoodDay(for: date)
        guard let index = day.entries.firstIndex(where: { $0.id == entry.id }) else { return }
        var changed = entry
        changed.updatedAt = now()
        day.entries[index] = changed
        day.updatedAt = changed.updatedAt
        await keepDay(day)
        await writeFood(changed)
    }

    public func removeFood(_ entry: FoodEntry, on date: Date) async {
        var day = storedFoodDay(for: date)
        day.entries.removeAll { $0.id == entry.id }
        day.removed.insert(entry.id)
        day.updatedAt = now()
        await keepDay(day)
        await deleteRemovedFoods()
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

    static let pendingFoodKey = "health.pendingFood"
    static let deletedFoodKey = "health.deletedFood"

    private func stored(_ key: String) -> Set<String> { Set(defaults.stringArray(forKey: key) ?? []) }

    /// Writes one entry. Every write of an entry carries the same sync ID, so Apple Health keeps one copy
    /// however often this runs. One that fails (the iPhone locked, the type turned off) is tried again at
    /// the next refresh.
    private func writeFood(_ entry: FoodEntry) async {
        guard saving.contains(.food), connected, let source else { return }
        let id = entry.id.uuidString
        defaults.set(stored(Self.pendingFoodKey).union([id]).sorted(), forKey: Self.pendingFoodKey)
        do {
            try await source.saveFood(entry.id, nutrients: entry.nutrients, at: entry.loggedAt, version: Int(entry.updatedAt.timeIntervalSince1970 * 1000))
            defaults.set(stored(Self.pendingFoodKey).subtracting([id]).sorted(), forKey: Self.pendingFoodKey)
        } catch {}
    }

    func retryFoodWrites() async {
        let pending = stored(Self.pendingFoodKey)
        guard !pending.isEmpty, saving.contains(.food), connected else { return }
        let entries = contents.days.values.flatMap(\.entries).filter { pending.contains($0.id.uuidString) }
        // What's gone from the diary has nothing left to write.
        defaults.set(entries.map(\.id.uuidString).sorted(), forKey: Self.pendingFoodKey)
        for entry in entries { await writeFood(entry) }
    }

    /// Takes out of Apple Health what was deleted from the diary, here or on another device. It runs even
    /// with saving off, so a deleted food never stays behind.
    func deleteRemovedFoods() async {
        guard connected, let source, source.isAvailable else { return }
        let done = stored(Self.deletedFoodKey)
        let waiting = contents.days.values.flatMap(\.removed).filter { !done.contains($0.uuidString) }
        for id in waiting {
            guard (try? await source.deleteFood(id)) != nil else { continue }
            defaults.set(stored(Self.deletedFoodKey).union([id.uuidString]).sorted(), forKey: Self.deletedFoodKey)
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
