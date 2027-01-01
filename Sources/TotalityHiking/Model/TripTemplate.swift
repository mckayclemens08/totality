import Foundation

/// A reusable trip: a route, a start time and a packing list, sealed and synced across devices.
public struct TripTemplate: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    /// A saved trail's OpenStreetMap ID, with its name and length kept for when it's no longer saved.
    public var trailID: String?
    public var trailName: String?
    public var trailMetres: Double?
    public var startHour: Int
    public var startMinute: Int
    /// How long the trip takes, for the Calendar event.
    public var hours: Double
    public var packing: [String]
    public var updatedAt: Date

    public static let nameLimit = 80
    public static let packingLimit = 40
    /// How a task made from a trip points back at its template.
    public static let itemPrefix = "template:"
    public static let hoursRange: ClosedRange<Double> = 0.5...24

    public init(
        id: UUID = UUID(), name: String = "", trailID: String? = nil, trailName: String? = nil, trailMetres: Double? = nil,
        startHour: Int = 8, startMinute: Int = 0, hours: Double = 2.5, packing: [String] = [], updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.trailID = trailID
        self.trailName = trailName
        self.trailMetres = trailMetres
        self.startHour = startHour
        self.startMinute = startMinute
        self.hours = hours
        self.packing = packing
        self.updatedAt = updatedAt
    }

    /// A past hike copied into a new plan: its route, time of day and length, and the packing list last
    /// used for that route. The hike itself is only read.
    public static func again(_ hike: Hike, trailName: String?, earlier: [TripTemplate], calendar: Calendar = .current) -> TripTemplate {
        let time = calendar.dateComponents([.hour, .minute], from: hike.startedAt)
        let last = earlier.filter { hike.trailID != nil ? $0.trailID == hike.trailID : $0.name == hike.title }
            .max { $0.updatedAt < $1.updatedAt }
        return TripTemplate(
            name: hike.title, trailID: hike.trailID, trailName: trailName ?? hike.title, trailMetres: hike.metres,
            startHour: time.hour ?? 8, startMinute: time.minute ?? 0, hours: (hike.seconds / 1800).rounded(.up) / 2,
            packing: last?.packing ?? []
        ).cleaned
    }

    public var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? (trailName ?? "Trip") : trimmed
    }

    /// Names trimmed and cut to length, empty packing items dropped.
    public var cleaned: TripTemplate {
        var copy = self
        copy.name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.nameLimit))
        copy.packing = packing.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.nameLimit)) }
            .filter { !$0.isEmpty }
            .prefix(Self.packingLimit)
            .map { $0 }
        copy.startHour = min(max(startHour, 0), 23)
        copy.startMinute = min(max(startMinute, 0), 59)
        copy.hours = min(max(hours, Self.hoursRange.lowerBound), Self.hoursRange.upperBound)
        return copy
    }
}

/// One trip made from a template, on a chosen day: what the review screen shows and what gets created.
public struct TripPlan: Sendable, Hashable {
    public let template: TripTemplate
    public let start: Date
    public let end: Date
    /// Packing items are due the evening before, at 6 PM, or at the start when that evening has passed.
    public let packingDue: Date
    /// Whether the start is still ahead; a trip that has started can't be made.
    public let isAhead: Bool

    public init(template: TripTemplate, day: Date, calendar: Calendar, now: Date = Date()) {
        self.template = template
        let midnight = calendar.startOfDay(for: day)
        let start = calendar.date(bySettingHour: template.startHour, minute: template.startMinute, second: 0, of: midnight) ?? midnight
        self.start = start
        end = start.addingTimeInterval(template.hours * 3600)
        let before = calendar.date(byAdding: .day, value: -1, to: midnight) ?? midnight
        let evening = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: before) ?? before
        packingDue = evening > now ? evening : start
        isAhead = start > now
    }
}

/// Which parts of a trip are made. Only what's missing is tried again.
public struct TripProgress: Sendable, Equatable {
    public var eventSaved = false
    public var eventFailed = false
    /// Packing items made in Tasks, by their place in the list.
    public var packed: Set<Int> = []
    public var packingFailed = false
    /// Nothing can make tasks or events right now (signed out, or the module is off).
    public var missingCalendar = false
    public var missingTasks = false
    /// The event's ID on a group's calendar, the same on a retry.
    public var eventID = UUID()

    public init() {}

    public func isDone(for plan: TripPlan) -> Bool {
        eventSaved && packed.count == plan.template.packing.count
    }

    public var hasFailure: Bool { eventFailed || packingFailed || missingCalendar || missingTasks }
}
