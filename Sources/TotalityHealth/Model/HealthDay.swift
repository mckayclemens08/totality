import Foundation

/// What Health may read from Apple Health (issue 304), each chosen on its own. Workouts aren't here: they're
/// written, not read, and come with Training.
public enum HealthReadKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case steps, activeEnergy, sleep, restingHeartRate, bodyWeight

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .steps: "Steps"
        case .activeEnergy: "Active energy"
        case .sleep: "Sleep"
        case .restingHeartRate: "Resting heart rate"
        case .bodyWeight: "Body weight"
        }
    }

    public var detail: String {
        switch self {
        case .steps: "Daily count"
        case .activeEnergy: "Energy burned moving"
        case .sleep: "Time asleep last night"
        case .restingHeartRate: "Daily resting value"
        case .bodyWeight: "Your weigh-ins"
        }
    }

    public var systemImage: String {
        switch self {
        case .steps: "figure.walk"
        case .activeEnergy: "flame"
        case .sleep: "bed.double"
        case .restingHeartRate: "heart"
        case .bodyWeight: "scalemass"
        }
    }
}

/// What Health saves to Apple Health, each with its own switch.
public enum HealthSaveKind: String, CaseIterable, Identifiable, Sendable {
    case workouts, food, hikes

    public var id: String { rawValue }
    public var title: String { "Save \(rawValue) there" }
    var defaultsKey: String { "health.writes.\(rawValue)" }

    /// All on, unless the one switch there used to be was off.
    static func stored(in defaults: UserDefaults) -> Set<HealthSaveKind> {
        let before = defaults.object(forKey: "health.writes") as? Bool ?? true
        return Set(allCases.filter { defaults.object(forKey: $0.defaultsKey) as? Bool ?? before })
    }
}

/// One night's sleep, as Apple Health recorded it.
public struct HealthSleep: Codable, Equatable, Sendable {
    public var asleep: TimeInterval
    public var start: Date
    public var end: Date

    public init(asleep: TimeInterval, start: Date, end: Date) {
        self.asleep = asleep
        self.start = start
        self.end = end
    }

    /// Time covered by the intervals, counting overlaps once (a watch and a phone may both record).
    static func covered(_ intervals: [(Date, Date)]) -> TimeInterval {
        var total: TimeInterval = 0
        var current: (Date, Date)?
        for interval in intervals.sorted(by: { $0.0 < $1.0 }) {
            if let open = current, interval.0 <= open.1 {
                current = (open.0, max(open.1, interval.1))
            } else {
                if let open = current { total += open.1.timeIntervalSince(open.0) }
                current = interval
            }
        }
        if let open = current { total += open.1.timeIntervalSince(open.0) }
        return total
    }
}

/// Today's numbers from Apple Health. Each is nil when Apple Health has none, or isn't allowed to say.
/// They're read live on this iPhone and never kept or uploaded (issue 304, answer 6).
public struct HealthDay: Equatable, Sendable {
    public var date: Date
    public var steps: Int?
    public var activeKilocalories: Double?
    /// When the active energy was last counted, for "by 6:40 pm".
    public var activeAsOf: Date?
    public var sleep: HealthSleep?
    public var restingHeartRate: Int?
    /// The resting average of the last four days, today's included.
    public var restingAverage: Int?
    public var kilograms: Double?
    public var weighedAt: Date?

    public init(
        date: Date, steps: Int? = nil, activeKilocalories: Double? = nil, activeAsOf: Date? = nil, sleep: HealthSleep? = nil,
        restingHeartRate: Int? = nil, restingAverage: Int? = nil, kilograms: Double? = nil, weighedAt: Date? = nil
    ) {
        self.date = date
        self.steps = steps
        self.activeKilocalories = activeKilocalories
        self.activeAsOf = activeAsOf
        self.sleep = sleep
        self.restingHeartRate = restingHeartRate
        self.restingAverage = restingAverage
        self.kilograms = kilograms
        self.weighedAt = weighedAt
    }

    /// Nothing at all came back: Apple Health is empty, or every type was turned down.
    public var isEmpty: Bool {
        steps == nil && activeKilocalories == nil && sleep == nil && restingHeartRate == nil && kilograms == nil
    }
}

/// How times read on Health's screens.
enum HealthClock {
    /// "7 h 12 m"
    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        return "\(minutes / 60) h \(minutes % 60) m"
    }

    /// "58 m", or "1 h 12 m" past an hour.
    static func minutes(_ seconds: TimeInterval) -> String {
        let minutes = max(Int((seconds / 60).rounded()), 0)
        if minutes == 0 { return seconds > 0 ? "under 1 m" : "0 m" }
        return minutes < 60 ? "\(minutes) m" : "\(minutes / 60) h \(minutes % 60) m"
    }

    /// "24:18", for a clock that's running.
    static func running(_ seconds: TimeInterval) -> String {
        let total = max(Int(seconds), 0)
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }

    /// "6:40 pm"
    static func time(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "h:mm a"
        return formatter.string(from: date).lowercased()
    }
}

extension HealthDay {
    /// Only what the person has left on to read.
    func keeping(_ kinds: Set<HealthReadKind>) -> HealthDay {
        var day = self
        if !kinds.contains(.steps) { day.steps = nil }
        if !kinds.contains(.activeEnergy) { day.activeKilocalories = nil; day.activeAsOf = nil }
        if !kinds.contains(.sleep) { day.sleep = nil }
        if !kinds.contains(.restingHeartRate) { day.restingHeartRate = nil; day.restingAverage = nil }
        if !kinds.contains(.bodyWeight) { day.kilograms = nil; day.weighedAt = nil }
        return day
    }
}
