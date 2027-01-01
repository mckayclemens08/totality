import Foundation

/// A finished bout of exercise another module recorded, such as a hike, as Health sees it (issue 304, answer
/// 10). It's only what Health shows and saves to Apple Health: no route or places. It comes from private
/// content, so it stays in memory on this device and is never stored or sent by Health.
public struct ActivityItem: Identifiable, Sendable, Hashable {
    public enum Kind: String, Sendable, Hashable { case hike }

    /// Means something only to the module that gave it.
    public let id: String
    public let module: ModuleID
    public let kind: Kind
    public let title: String
    public let start: Date
    public let end: Date
    /// Seconds moving, which can be less than end − start after a pause.
    public let seconds: TimeInterval
    public let metres: Double
    public let climb: Double

    public init(id: String, module: ModuleID, kind: Kind, title: String, start: Date, end: Date, seconds: TimeInterval, metres: Double, climb: Double) {
        self.id = id
        self.module = module
        self.kind = kind
        self.title = title
        self.start = start
        self.end = end
        self.seconds = seconds
        self.metres = metres
        self.climb = climb
    }
}

/// A module that records exercise of its own, so Health can count it beside lifting without either importing
/// the other.
public protocol ActivityProvider: ContentHandler {
    /// Everything finished from `start` up to `end`, in no particular order.
    func activities(from start: Date, to end: Date) async -> [ActivityItem]
}

/// A module that copies recorded activities to the phone's health store, and says which ones got there.
public protocol ActivitySaveReporter: ContentHandler {
    /// True only after a write succeeded.
    func hasSaved(activity id: String) async -> Bool
}

extension ModuleRegistry {
    public func isActivityInHealth(_ id: String) async -> Bool {
        for reporter in handlers.compactMap({ $0 as? any ActivitySaveReporter }) where await reporter.hasSaved(activity: id) {
            return true
        }
        return false
    }

    /// Every finished activity from `start` up to `end`, from every module that records some.
    public func activities(from start: Date, to end: Date) async -> [ActivityItem] {
        var items: [ActivityItem] = []
        for provider in handlers.compactMap({ $0 as? any ActivityProvider }) {
            items += await provider.activities(from: start, to: end)
        }
        return items
    }
}
