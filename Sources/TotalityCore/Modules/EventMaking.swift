import Foundation

/// An event another module asks the Calendar to make, like a trip from a Hiking template. Nothing is made
/// until the person approves it on a review screen.
public struct EventPlan: Sendable, Hashable {
    public var title: String
    public var start: Date
    public var end: Date
    public var location: String
    public var notes: String

    public init(title: String, start: Date, end: Date, location: String = "", notes: String = "") {
        self.title = title
        self.start = start
        self.end = end
        self.location = location
        self.notes = notes
    }
}

public enum EventMakingError: Error, Equatable {
    case notSaved
}

/// The Calendar, as other modules see it: the app hands it over, so no module imports another.
@MainActor
public protocol EventMaker: AnyObject {
    /// Saves the event on Totality's own calendar.
    func makeEvent(_ plan: EventPlan) async throws
}
