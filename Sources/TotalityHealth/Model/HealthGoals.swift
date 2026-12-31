import Foundation

/// What the person aims for each day (issue 304, answer 9): energy and macros, and steps. They come from the
/// calculator or are set by hand, and are kept in kcal and grams whatever the units.
public struct HealthGoals: Codable, Equatable, Sendable {
    public var kilocalories: Double
    public var protein: Double
    public var carbs: Double
    public var fat: Double
    public var steps: Int

    public init(kilocalories: Double, protein: Double, carbs: Double, fat: Double, steps: Int) {
        self.kilocalories = kilocalories
        self.protein = protein
        self.carbs = carbs
        self.fat = fat
        self.steps = steps
    }

    /// Where goals start before the person sets any: a common middle, labelled as such in settings.
    public static let starting = HealthGoals(kilocalories: 2000, protein: 120, carbs: 230, fat: 65, steps: 10_000)

    /// The highest and lowest a goal may be set to, so a slip of the finger can't set 20,000 kcal.
    public static let energyRange: ClosedRange<Double> = 1000...6000
    public static let gramsRange: ClosedRange<Double> = 0...600
    public static let stepsRange: ClosedRange<Int> = 1000...50_000

    /// The same goals with each number kept in its range.
    public var clamped: HealthGoals {
        HealthGoals(
            kilocalories: min(max(kilocalories, Self.energyRange.lowerBound), Self.energyRange.upperBound),
            protein: min(max(protein, Self.gramsRange.lowerBound), Self.gramsRange.upperBound),
            carbs: min(max(carbs, Self.gramsRange.lowerBound), Self.gramsRange.upperBound),
            fat: min(max(fat, Self.gramsRange.lowerBound), Self.gramsRange.upperBound),
            steps: min(max(steps, Self.stepsRange.lowerBound), Self.stepsRange.upperBound)
        )
    }
}

/// The details the calculator needs. They stay sealed on this iPhone and are only used to work out goals.
public struct BodyDetails: Codable, Equatable, Sendable {
    /// The formula has one version for each; it's only used for the arithmetic.
    public enum Formula: String, Codable, Sendable, CaseIterable, Identifiable {
        case female, male
        public var id: String { rawValue }
        public var name: String { self == .female ? "Female" : "Male" }
    }

    public enum Activity: String, Codable, Sendable, CaseIterable, Identifiable {
        case little, light, moderate, very, extra
        public var id: String { rawValue }

        public var name: String {
            switch self {
            case .little: "Little"
            case .light: "Light"
            case .moderate: "Moderate"
            case .very: "Very active"
            case .extra: "Extra active"
            }
        }

        public var detail: String {
            switch self {
            case .little: "Mostly sitting, little exercise"
            case .light: "Exercise 1–3 days a week"
            case .moderate: "Exercise 3–5 days a week"
            case .very: "Hard exercise 6–7 days a week"
            case .extra: "Hard daily exercise and a physical job"
            }
        }

        /// The usual multipliers on resting energy.
        public var factor: Double {
            switch self {
            case .little: 1.2
            case .light: 1.375
            case .moderate: 1.55
            case .very: 1.725
            case .extra: 1.9
            }
        }
    }

    public enum Aim: String, Codable, Sendable, CaseIterable, Identifiable {
        case lose, keep, gain
        public var id: String { rawValue }
        public var name: String {
            switch self {
            case .lose: "Lose"
            case .keep: "Stay the same"
            case .gain: "Gain"
            }
        }
    }

    public var kilograms: Double
    public var centimetres: Double
    public var age: Int
    public var formula: Formula
    public var activity: Activity
    public var aim: Aim

    public init(kilograms: Double, centimetres: Double, age: Int, formula: Formula, activity: Activity, aim: Aim) {
        self.kilograms = kilograms
        self.centimetres = centimetres
        self.age = age
        self.formula = formula
        self.activity = activity
        self.aim = aim
    }

    public static let ageRange = 13...100
    public static let kilogramRange: ClosedRange<Double> = 30...300
    public static let centimetreRange: ClosedRange<Double> = 120...230

    public var isSensible: Bool {
        Self.ageRange.contains(age) && Self.kilogramRange.contains(kilograms) && Self.centimetreRange.contains(centimetres)
    }
}

/// Goals from body details (issue 304, answer 9): Mifflin-St Jeor resting energy times activity, then a
/// steady change for losing or gaining. Protein is 1.6–2.2 g per kg, fat a quarter of energy, and carbs the
/// rest. Every number can still be changed by hand afterwards.
public enum GoalCalculator {
    /// Resting energy, kcal a day.
    public static func resting(_ body: BodyDetails) -> Double {
        let base = 10 * body.kilograms + 6.25 * body.centimetres - 5 * Double(body.age)
        return base + (body.formula == .male ? 5 : -161)
    }

    /// Energy used in a day with activity, before any aim.
    public static func maintenance(_ body: BodyDetails) -> Double {
        resting(body) * body.activity.factor
    }

    /// The safe floor: the calculator never suggests eating less than this, whatever the aim.
    public static func floor(_ body: BodyDetails) -> Double { body.formula == .male ? 1500 : 1200 }

    /// The sum behind a calculated energy goal, in kcal: `resting + moving + change` is the goal, unless the
    /// safe floor raised it.
    public struct Working: Equatable, Sendable {
        public let resting: Double
        public let moving: Double
        public let change: Double
        public let total: Double
        public let raised: Bool
    }

    public static func working(for body: BodyDetails) -> Working {
        func tens(_ value: Double) -> Double { (value / 10).rounded() * 10 }
        let rest = tens(resting(body))
        let change = change(body.aim)
        return Working(
            resting: rest, moving: tens(maintenance(body)) - rest, change: change,
            total: goals(for: body).kilocalories, raised: maintenance(body) + change < floor(body)
        )
    }

    static func change(_ aim: BodyDetails.Aim) -> Double {
        switch aim {
        case .lose: -500
        case .keep: 0
        case .gain: 300
        }
    }

    public static func goals(for body: BodyDetails, steps: Int = HealthGoals.starting.steps) -> HealthGoals {
        let energy = max(maintenance(body) + change(body.aim), floor(body))
        let kilocalories = (energy / 10).rounded() * 10
        // More protein while losing keeps muscle; the range's low end is enough to keep weight.
        let perKilogram: Double = switch body.aim {
        case .lose: 2.0
        case .keep: 1.6
        case .gain: 1.8
        }
        let protein = (body.kilograms * perKilogram).rounded()
        let fat = (kilocalories * 0.25 / 9).rounded()
        let carbs = max(((kilocalories - protein * 4 - fat * 9) / 4).rounded(), 0)
        return HealthGoals(kilocalories: kilocalories, protein: protein, carbs: carbs, fat: fat, steps: steps).clamped
    }
}

/// Everything Health keeps about the person in v1: goals, and the details the calculator used.
public struct HealthSettings: Codable, Equatable, Sendable {
    public var goals: HealthGoals
    /// False until the person sets goals, by the calculator or by hand.
    public var goalsSet: Bool
    public var body: BodyDetails?
    /// When these were last changed, so the newer of two devices' copies wins.
    public var updatedAt: Date
    /// Set once this account has been told where the words of a food search go.
    public var toldFoodSearch: Bool?

    public init(goals: HealthGoals = .starting, goalsSet: Bool = false, body: BodyDetails? = nil, updatedAt: Date = .distantPast) {
        self.goals = goals
        self.goalsSet = goalsSet
        self.body = body
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey { case goals, goalsSet, body, updatedAt, toldFoodSearch }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        goals = try c.decode(HealthGoals.self, forKey: .goals)
        goalsSet = try c.decode(Bool.self, forKey: .goalsSet)
        body = try c.decodeIfPresent(BodyDetails.self, forKey: .body)
        // Saved on this iPhone before sync, which didn't keep a time.
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? .distantPast
        toldFoodSearch = try c.decodeIfPresent(Bool.self, forKey: .toldFoodSearch)
    }
}
