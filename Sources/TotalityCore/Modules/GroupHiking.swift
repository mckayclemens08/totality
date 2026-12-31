import Foundation

/// What one person's phone tells one group about their hiking, sealed in the group's room like a message: whether
/// they're on the group's board, the season, and the miles and feet climbed in it. No trail, date, hike or place.
public struct HikingRecord: Codable, Sendable, Equatable {
    public var onBoard: Bool
    /// The boards' season, like "2026-Q4". Empty in an empty record.
    public var season: String
    public var miles: Double
    public var feet: Double

    public init(onBoard: Bool, season: String, miles: Double, feet: Double) {
        self.onBoard = onBoard
        self.season = season
        self.miles = miles
        self.feet = feet
    }

    /// Takes back whatever was shared before.
    public static let empty = HikingRecord(onBoard: false, season: "", miles: 0, feet: 0)
    public var isEmpty: Bool { season.isEmpty }

    /// Far past what anyone can walk or climb in one season. It comes from someone else's phone.
    public static let mostMiles = 5_000.0
    public static let mostFeet = 2_000_000.0

    public var isPossible: Bool {
        if isEmpty { return self == .empty }
        return season.count <= 8 && miles.isFinite && feet.isFinite
            && (0...Self.mostMiles).contains(miles) && (0...Self.mostFeet).contains(feet)
    }
}

/// A group as Hiking sees it.
public struct HikingGroup: Sendable, Equatable, Identifiable {
    public let room: String
    public let name: String
    /// Everyone who has joined, you too, by lowercased handle.
    public let people: Set<String>
    public let me: String
    /// The latest believable record of each of those people.
    public let records: [String: HikingRecord]
    /// Whether you may put an event on its calendar.
    public let canAddEvents: Bool
    public var id: String { room }

    public init(room: String, name: String, people: Set<String>, me: String, records: [String: HikingRecord], canAddEvents: Bool) {
        self.room = room
        self.name = name
        self.people = people
        self.me = me
        self.records = records
        self.canAddEvents = canAddEvents
    }
}

/// Groups, as Hiking sees them: the app hands it over, so no module imports another.
@MainActor
public protocol GroupHiking: AnyObject {
    /// The groups you're in, or nil when they can't be read just now.
    func hikingGroups() async -> [HikingGroup]?
    /// Replaces your record in the group. It never shows as a message.
    func postHikingRecord(_ record: HikingRecord, to room: String) async throws
    /// Puts an event on the group's calendar. The same `id` again doesn't make a second one.
    func makeGroupEvent(_ plan: EventPlan, id: UUID, in room: String) async throws
}
