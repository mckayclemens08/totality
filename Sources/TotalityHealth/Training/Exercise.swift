import Foundation

/// One lift or movement (issue 304, answer 8): free-exercise-db's, plus the person's own.
public struct Exercise: Codable, Equatable, Hashable, Sendable, Identifiable {
    /// free-exercise-db's muscle groups.
    public enum Muscle: String, Codable, Sendable, CaseIterable, Identifiable {
        case chest, shoulders, biceps, triceps, forearms, lats, middleBack, lowerBack, traps, neck
        case abdominals, quadriceps, hamstrings, glutes, adductors, abductors, calves

        public var id: String { rawValue }
        public var name: String {
            switch self {
            case .middleBack: "Middle back"
            case .lowerBack: "Lower back"
            default: rawValue.capitalized
            }
        }
    }

    public enum Equipment: String, Codable, Sendable, CaseIterable, Identifiable {
        case barbell, dumbbell, machine, cable, bodyweight, kettlebell, band, other
        public var id: String { rawValue }
        public var name: String { rawValue.capitalized }
        /// Bodyweight and band moves log reps, with added weight optional.
        public var addsWeight: Bool { self != .bodyweight && self != .band }
    }

    public let id: String
    public var name: String
    public var muscle: Muscle
    public var secondary: [Muscle]
    public var equipment: Equipment
    /// beginner, intermediate or expert; nil for the person's own.
    public var level: String?
    /// How to do it, step by step; empty for the person's own.
    public var steps: [String]
    public var isCustom: Bool

    public init(
        id: String, name: String, muscle: Muscle, secondary: [Muscle] = [], equipment: Equipment,
        level: String? = nil, steps: [String] = [], isCustom: Bool = false
    ) {
        self.id = id
        self.name = name
        self.muscle = muscle
        self.secondary = secondary
        self.equipment = equipment
        self.level = level
        self.steps = steps
        self.isCustom = isCustom
    }

    private enum CodingKeys: String, CodingKey { case id, name, muscle, secondary, equipment, level, steps, isCustom }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        muscle = try c.decode(Muscle.self, forKey: .muscle)
        secondary = try c.decodeIfPresent([Muscle].self, forKey: .secondary) ?? []
        equipment = try c.decode(Equipment.self, forKey: .equipment)
        level = try c.decodeIfPresent(String.self, forKey: .level)
        steps = try c.decodeIfPresent([String].self, forKey: .steps) ?? []
        isCustom = try c.decodeIfPresent(Bool.self, forKey: .isCustom) ?? false
    }

    /// A new exercise of the person's own, with a random ID that can't clash with a built-in one.
    public static func custom(name: String, muscle: Muscle, equipment: Equipment) -> Exercise {
        Exercise(id: "custom." + UUID().uuidString.lowercased(), name: name, muscle: muscle, equipment: equipment, isCustom: true)
    }
}

/// The built-in list: free-exercise-db (github.com/yuhonas/free-exercise-db, Unlicense), 757 lifts and
/// movements without its stretches or photos. IDs are the database's own and never change, because workouts
/// refer to them.
public enum ExerciseCatalog {
    public static let builtIn: [Exercise] = {
        guard let url = Bundle.module.url(forResource: "exercises", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Exercise].self, from: data)) ?? []
    }()

    public static let byID: [String: Exercise] = Dictionary(builtIn.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

    /// Exercises whose name has every word typed, best matches first: names starting with the words, then
    /// common equipment, then alphabetical.
    public static func search(_ query: String, in list: [Exercise], muscle: Exercise.Muscle? = nil) -> [Exercise] {
        let words = query.lowercased().split(whereSeparator: { $0.isWhitespace || $0 == "-" }).map(String.init)
        return list
            .filter { muscle == nil || $0.muscle == muscle }
            .filter { exercise in
                let name = exercise.name.lowercased()
                return words.allSatisfy { name.contains($0) }
            }
            .sorted { a, b in
                let aStarts = words.first.map { a.name.lowercased().hasPrefix($0) } ?? false
                let bStarts = words.first.map { b.name.lowercased().hasPrefix($0) } ?? false
                if aStarts != bStarts { return aStarts }
                if a.isCustom != b.isCustom { return a.isCustom }
                return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
    }
}
