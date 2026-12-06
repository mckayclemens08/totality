import Foundation

/// One set: weight in kg (0 for bodyweight) and reps. Only finished sets count.
public struct WorkoutSet: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var kilograms: Double
    public var reps: Int
    public var isDone: Bool

    public init(id: UUID = UUID(), kilograms: Double, reps: Int, isDone: Bool = false) {
        self.id = id
        self.kilograms = kilograms
        self.reps = reps
        self.isDone = isDone
    }

    /// Estimated one-rep max (Epley). A single is itself.
    public var estimatedMax: Double {
        guard reps > 0, kilograms > 0 else { return 0 }
        return reps == 1 ? kilograms : kilograms * (1 + Double(reps) / 30)
    }

    public var volume: Double { isDone ? kilograms * Double(reps) : 0 }
}

/// One exercise within a workout, with its sets in order.
public struct WorkoutEntry: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var exerciseID: String
    public var sets: [WorkoutSet]

    public init(id: UUID = UUID(), exerciseID: String, sets: [WorkoutSet] = []) {
        self.id = id
        self.exerciseID = exerciseID
        self.sets = sets
    }

    public var doneSets: [WorkoutSet] { sets.filter { $0.isDone && $0.reps > 0 } }

    /// The best finished set: heaviest, then most reps.
    public var bestSet: WorkoutSet? {
        doneSets.max { ($0.kilograms, $0.reps) < ($1.kilograms, $1.reps) }
    }
}

/// A lifting session (issue 304, Training), sealed on this iPhone. A hike from Hiking shows beside these
/// but isn't one: it stays Hiking's and arrives through the registry.
public struct Workout: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var title: String
    public var routineID: UUID?
    public var startedAt: Date
    public var endedAt: Date?
    public var entries: [WorkoutEntry]
    /// Set once the workout was saved to Apple Health, so it's never saved twice.
    public var savedToHealth: Bool
    /// When it was last changed, so the newer of two devices' copies wins.
    public var updatedAt: Date

    public init(
        id: UUID = UUID(), title: String, routineID: UUID? = nil, startedAt: Date, endedAt: Date? = nil,
        entries: [WorkoutEntry] = [], savedToHealth: Bool = false, updatedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.routineID = routineID
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.entries = entries
        self.savedToHealth = savedToHealth
        self.updatedAt = updatedAt ?? startedAt
    }

    public var isFinished: Bool { endedAt != nil }
    public var volume: Double { entries.reduce(0) { $0 + $1.sets.reduce(0) { $0 + $1.volume } } }
    public var doneSetCount: Int { entries.reduce(0) { $0 + $1.doneSets.count } }
    public var seconds: TimeInterval { (endedAt ?? Date()).timeIntervalSince(startedAt) }
}

/// A list of exercises to repeat, such as "Upper A".
public struct Routine: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var exerciseIDs: [String]
    public var updatedAt: Date

    public init(id: UUID = UUID(), name: String, exerciseIDs: [String], updatedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.exerciseIDs = exerciseIDs
        self.updatedAt = updatedAt
    }
}

/// A personal record set in a workout.
public struct PersonalRecord: Equatable, Sendable, Identifiable {
    public enum Kind: Equatable, Sendable { case heaviest, estimatedMax }
    public var exerciseID: String
    public var kind: Kind
    public var set: WorkoutSet
    /// The earlier best it beat, if there was one.
    public var previous: Double?
    public var id: String { "\(exerciseID).\(kind)" }
}

/// Workout arithmetic: last time's sets, records and weekly totals.
public enum TrainingStats {
    /// The most recent finished workout's sets for an exercise, to show beside each set.
    public static func previousSets(for exerciseID: String, in history: [Workout], before date: Date) -> [WorkoutSet] {
        history
            .filter { $0.isFinished && $0.startedAt < date }
            .sorted { $0.startedAt > $1.startedAt }
            .lazy
            .compactMap { $0.entries.first { $0.exerciseID == exerciseID }?.doneSets }
            .first { !$0.isEmpty } ?? []
    }

    /// Records the workout set against everything before it: a heavier best set, or a higher estimated max.
    public static func records(in workout: Workout, history: [Workout]) -> [PersonalRecord] {
        let earlier = history.filter { $0.id != workout.id && $0.isFinished && $0.startedAt < workout.startedAt }
        var records: [PersonalRecord] = []
        for entry in workout.entries {
            let before = earlier.flatMap { $0.entries.filter { $0.exerciseID == entry.exerciseID }.flatMap(\.doneSets) }
            guard !before.isEmpty else { continue }
            let heaviestBefore = before.map(\.kilograms).max() ?? 0
            let maxBefore = before.map(\.estimatedMax).max() ?? 0
            if let best = entry.doneSets.max(by: { $0.kilograms < $1.kilograms }), best.kilograms > heaviestBefore {
                records.append(PersonalRecord(exerciseID: entry.exerciseID, kind: .heaviest, set: best, previous: heaviestBefore))
            } else if let best = entry.doneSets.max(by: { $0.estimatedMax < $1.estimatedMax }), best.estimatedMax > maxBefore + 0.01 {
                records.append(PersonalRecord(exerciseID: entry.exerciseID, kind: .estimatedMax, set: best, previous: maxBefore))
            }
        }
        return records
    }

    /// The days of the week (Sunday first, in the calendar's own order) that had a workout or a hike.
    public static func activeDays(in week: Date, dates: [Date], calendar: Calendar = .current) -> Set<Int> {
        guard let interval = calendar.dateInterval(of: .weekOfYear, for: week) else { return [] }
        return Set(dates.filter { interval.contains($0) }.map { calendar.component(.weekday, from: $0) })
    }
}
