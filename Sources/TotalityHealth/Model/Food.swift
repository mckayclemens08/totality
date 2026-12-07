import Foundation

/// Energy and the three macros. Stored per 100 g on a food, and scaled for what was eaten.
public struct Nutrients: Codable, Equatable, Hashable, Sendable {
    public var kilocalories: Double
    public var protein: Double
    public var carbs: Double
    public var fat: Double

    public init(kilocalories: Double = 0, protein: Double = 0, carbs: Double = 0, fat: Double = 0) {
        self.kilocalories = kilocalories
        self.protein = protein
        self.carbs = carbs
        self.fat = fat
    }

    public static let zero = Nutrients()

    public func scaled(by factor: Double) -> Nutrients {
        Nutrients(kilocalories: kilocalories * factor, protein: protein * factor, carbs: carbs * factor, fat: fat * factor)
    }

    public static func + (lhs: Nutrients, rhs: Nutrients) -> Nutrients {
        Nutrients(
            kilocalories: lhs.kilocalories + rhs.kilocalories, protein: lhs.protein + rhs.protein,
            carbs: lhs.carbs + rhs.carbs, fat: lhs.fat + rhs.fat
        )
    }

    /// Nothing a food database would give for a real food: no energy and no macros.
    public var isEmpty: Bool { kilocalories <= 0 && protein <= 0 && carbs <= 0 && fat <= 0 }
}

/// A named amount of a food, such as "1 medium" or "1 cup", in grams.
public struct Serving: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var grams: Double

    public init(name: String, grams: Double) {
        self.name = name
        self.grams = grams
    }
}

/// A food as found in a database or made by the person (issue 304, answer 1).
public struct FoodItem: Codable, Equatable, Hashable, Sendable, Identifiable {
    public enum Source: String, Codable, Sendable {
        /// USDA FoodData Central, public domain.
        case usda
        /// Open Food Facts, open data (ODbL).
        case openFoodFacts
        /// The person's own.
        case custom
    }

    /// The source's own ID with a prefix ("usda.", "off.", "custom."), so the same food is the same item.
    public let id: String
    public var name: String
    public var brand: String?
    public var per100g: Nutrients
    /// Named amounts, besides grams. Empty means grams only.
    public var servings: [Serving]
    public var source: Source

    public init(id: String, name: String, brand: String? = nil, per100g: Nutrients, servings: [Serving] = [], source: Source) {
        self.id = id
        self.name = name
        self.brand = brand
        self.per100g = per100g
        self.servings = servings
        self.source = source
    }

    public static func custom(name: String, per100g: Nutrients, servings: [Serving] = []) -> FoodItem {
        FoodItem(id: "custom." + UUID().uuidString.lowercased(), name: name, per100g: per100g, servings: servings, source: .custom)
    }

    /// What's in this many grams.
    public func nutrients(grams: Double) -> Nutrients { per100g.scaled(by: max(grams, 0) / 100) }
}

public enum Meal: String, Codable, Sendable, CaseIterable, Identifiable {
    case breakfast, lunch, dinner, snacks

    public var id: String { rawValue }
    public var name: String { rawValue.capitalized }

    /// The meal it probably is at this time of day, for the Add sheet's default.
    public static func around(_ date: Date, calendar: Calendar = .current) -> Meal {
        switch calendar.component(.hour, from: date) {
        case 4..<11: .breakfast
        case 11..<16: .lunch
        case 16..<21: .dinner
        default: .snacks
        }
    }
}

/// One thing eaten: a copy of the food as it was, so a database change never rewrites the diary.
public struct FoodEntry: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var meal: Meal
    public var food: FoodItem
    public var grams: Double
    /// The serving it was picked as, like "1 medium", with how many. Nil means it was weighed in grams.
    public var serving: Serving?
    public var servingCount: Double
    public var loggedAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(), meal: Meal, food: FoodItem, grams: Double, serving: Serving? = nil, servingCount: Double = 1,
        loggedAt: Date, updatedAt: Date? = nil
    ) {
        self.id = id
        self.meal = meal
        self.food = food
        self.grams = grams
        self.serving = serving
        self.servingCount = servingCount
        self.loggedAt = loggedAt
        self.updatedAt = updatedAt ?? loggedAt
    }

    public var nutrients: Nutrients { food.nutrients(grams: grams) }

    /// "200 g" or "1 medium" or "2 × 1 cup".
    public var amountText: String {
        guard let serving else { return "\(FoodText.number(grams)) g" }
        return servingCount == 1 ? serving.name : "\(FoodText.number(servingCount)) × \(serving.name)"
    }
}

/// One day's diary. Every device writes the same day to the same item, so two phones logging lunch at once
/// meet in a merge that keeps both.
public struct FoodDay: Codable, Equatable, Sendable {
    /// "2026-12-06", in the calendar of the device that logged it.
    public var day: String
    public var entries: [FoodEntry]
    /// Entries removed on purpose, so a merge doesn't bring them back.
    public var removed: Set<UUID>
    public var updatedAt: Date

    public init(day: String, entries: [FoodEntry] = [], removed: Set<UUID> = [], updatedAt: Date = .distantPast) {
        self.day = day
        self.entries = entries
        self.removed = removed
        self.updatedAt = updatedAt
    }

    public var total: Nutrients { entries.reduce(.zero) { $0 + $1.nutrients } }

    public func entries(in meal: Meal) -> [FoodEntry] {
        entries.filter { $0.meal == meal }.sorted { $0.loggedAt < $1.loggedAt }
    }

    /// Both copies as one: every entry either side has, the newer edit of each, minus anything either removed.
    public static func merged(_ one: FoodDay, _ other: FoodDay) -> FoodDay {
        let removed = one.removed.union(other.removed)
        var byID: [UUID: FoodEntry] = [:]
        for entry in one.entries + other.entries where !removed.contains(entry.id) {
            if let kept = byID[entry.id], kept.updatedAt >= entry.updatedAt { continue }
            byID[entry.id] = entry
        }
        return FoodDay(
            day: one.day, entries: byID.values.sorted { ($0.loggedAt, $0.id.uuidString) < ($1.loggedAt, $1.id.uuidString) },
            removed: removed, updatedAt: max(one.updatedAt, other.updatedAt)
        )
    }

    /// The label for a date: its year, month and day in this calendar.
    public static func key(for date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// The start of the day a label names, in this calendar.
    public static func date(for key: String, calendar: Calendar = .current) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}

enum FoodText {
    /// 150, 1.5, 0.25: no trailing zeros, at most two places.
    static func number(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...2)).grouping(.never))
    }
}
