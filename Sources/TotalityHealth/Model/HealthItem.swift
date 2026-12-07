import Foundation

/// The person's own foods and exercises, and which hikes went to Apple Health: one synced record per person.
public struct HealthLibrary: Codable, Equatable, Sendable {
    public var foods: [FoodItem]
    public var exercises: [Exercise]
    /// Foods and exercises deleted on purpose, so a merge doesn't bring them back.
    public var removed: Set<String>
    /// Hikes already saved to Apple Health as hiking workouts, by Hiking's ID, so none is saved twice.
    public var savedHikes: Set<String>

    public init(foods: [FoodItem] = [], exercises: [Exercise] = [], removed: Set<String> = [], savedHikes: Set<String> = []) {
        self.foods = foods
        self.exercises = exercises
        self.removed = removed
        self.savedHikes = savedHikes
    }

    /// Both copies as one: everything either has, minus what either removed. For the same ID, `one` wins.
    public static func merged(_ one: HealthLibrary, _ other: HealthLibrary) -> HealthLibrary {
        let removed = one.removed.union(other.removed)
        func union<T: Identifiable>(_ a: [T], _ b: [T]) -> [T] where T.ID == String {
            var seen = Set<String>()
            return (a + b).filter { !removed.contains($0.id) && seen.insert($0.id).inserted }
        }
        return HealthLibrary(
            foods: union(one.foods, other.foods), exercises: union(one.exercises, other.exercises),
            removed: removed, savedHikes: one.savedHikes.union(other.savedHikes)
        )
    }
}

/// One synced Health item (kind `health_item`). Which of these it is stays inside the seal.
public enum HealthItem: Codable, Equatable, Sendable {
    case workout(Workout)
    case routine(Routine)
    case foodDay(FoodDay)
    case library(HealthLibrary)
    case settings(HealthSettings)

    /// Both sides changed the same item. Days, the library and goals merge; a workout or routine keeps
    /// the newer whole, and a tie keeps `local`.
    static func merged(local: HealthItem, remote: HealthItem) -> HealthItem {
        switch (local, remote) {
        case let (.foodDay(a), .foodDay(b)): .foodDay(FoodDay.merged(a, b))
        case let (.library(a), .library(b)): .library(HealthLibrary.merged(a, b))
        case let (.settings(a), .settings(b)): .settings(b.updatedAt > a.updatedAt ? b : a)
        case let (.workout(a), .workout(b)): .workout(b.updatedAt > a.updatedAt ? b : a)
        case let (.routine(a), .routine(b)): .routine(b.updatedAt > a.updatedAt ? b : a)
        default: local
        }
    }
}

/// Everything Health keeps, as opened on this device.
public struct HealthContents: Equatable, Sendable {
    public var workouts: [Workout] = []
    public var routines: [Routine] = []
    public var days: [String: FoodDay] = [:]
    public var library = HealthLibrary()
    public var settings: HealthSettings?
    /// Items that would not open. The screen says so instead of hiding them.
    public var unreadable = 0

    public init() {}
}
