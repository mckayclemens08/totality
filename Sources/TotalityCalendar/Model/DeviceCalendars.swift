import EventKit
import Foundation

public struct DeviceCalendar: Identifiable, Sendable, Hashable {
    public let id: String
    public let title: String
    public let account: String
}

/// An event from somewhere other than Totality, shown read-only: a calendar on the device, like Apple's
/// or a Google account added to it, or a Google account connected in Totality. Device ones aren't
/// written to Totality's storage at all. Google ones are kept sealed on this device only.
public struct DeviceEvent: Identifiable, Sendable, Hashable {
    public enum Origin: Sendable, Hashable {
        /// Read through the system's calendars.
        case device
        /// Read from Google Calendar by Totality itself, with Google's own page for it.
        case google(account: String, link: URL?)
    }

    public let id: String
    public let title: String
    public let location: String
    public let notes: String
    public let start: Date
    public let end: Date
    public let isAllDay: Bool
    public let calendarTitle: String
    public var origin: Origin = .device
    /// Where a Google event lives, for changing it. Nil for everything else.
    public var google: GoogleEventKey?
    var externalID: String?
    var timeZoneID: String?
    var originalStart: Date?
}

/// One Google event and the calendar it's on, which is everything needed to change it.
public struct GoogleEventKey: Sendable, Hashable {
    public let account: String
    public let calendar: String
    public let calendarTitle: String
    public let event: GoogleCalendarEvent
    /// It's on the person's own calendar and the account allows editing (issue 88, decision 3).
    public let canEdit: Bool
    /// It's on the person's own calendar, but the account hasn't allowed editing yet.
    public let canAllowEditing: Bool

    public var repeats: Bool { event.seriesID != nil }
}

/// One of the person's own Google calendars that Totality can add events to.
public struct GoogleTarget: Sendable, Hashable, Identifiable {
    public let account: String
    public let calendar: String
    public let title: String

    public var id: String { "\(account)\n\(calendar)" }
}

public enum DeviceCalendarAccess: Sendable {
    case notAsked, allowed, denied
}

public protocol DeviceCalendarSource: Sendable {
    func access() -> DeviceCalendarAccess
    func requestAccess() async -> Bool
    func calendars() -> [DeviceCalendar]
    func events(from start: Date, to end: Date, calendarIDs: Set<String>) -> [DeviceEvent]
    func events(externalID: String, calendarIDs: Set<String>) -> [DeviceEvent]
}

public extension DeviceCalendarSource {
    func events(externalID: String, calendarIDs: Set<String>) -> [DeviceEvent] { [] }
}

/// This iPhone's calendars as one account sees them. iOS allows the app as a whole, so each account on it
/// turns them on for itself, and until then they read as never asked.
public final class AccountDeviceCalendars: DeviceCalendarSource, @unchecked Sendable {
    private static let key = "calendar.showsDeviceCalendars"
    private static let claimedKey = "calendar.deviceCalendarsClaimed"
    private let system: any DeviceCalendarSource
    private let account: UserDefaults

    /// Allowed before the choice was each account's own: the first account to open keeps them, once.
    /// `device` is the settings the whole iPhone shares.
    public init(_ system: any DeviceCalendarSource, account: UserDefaults, device: UserDefaults = .standard) {
        self.system = system
        self.account = account
        guard !device.bool(forKey: Self.claimedKey) else { return }
        device.set(true, forKey: Self.claimedKey)
        if system.access() == .allowed { account.set(true, forKey: Self.key) }
    }

    private var isOn: Bool { account.bool(forKey: Self.key) }

    public func access() -> DeviceCalendarAccess {
        let allowed = system.access()
        return allowed == .allowed && !isOn ? .notAsked : allowed
    }

    public func requestAccess() async -> Bool {
        let allowed = await system.requestAccess()
        if allowed { account.set(true, forKey: Self.key) }
        return allowed
    }

    public func calendars() -> [DeviceCalendar] { isOn ? system.calendars() : [] }

    public func events(from start: Date, to end: Date, calendarIDs: Set<String>) -> [DeviceEvent] {
        isOn ? system.events(from: start, to: end, calendarIDs: calendarIDs) : []
    }

    public func events(externalID: String, calendarIDs: Set<String>) -> [DeviceEvent] {
        isOn ? system.events(externalID: externalID, calendarIDs: calendarIDs) : []
    }
}

/// EventKit's store has no concurrency annotations, but Apple documents it as safe across threads.
public final class SystemCalendarSource: DeviceCalendarSource, @unchecked Sendable {
    private let store = EKEventStore()

    public init() {}

    public func access() -> DeviceCalendarAccess {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: .allowed
        case .notDetermined: .notAsked
        default: .denied
        }
    }

    public func requestAccess() async -> Bool {
        let allowed = (try? await store.requestFullAccessToEvents()) ?? false
        if allowed { store.reset() }
        return allowed
    }

    public func calendars() -> [DeviceCalendar] {
        guard access() == .allowed else { return [] }
        return store.calendars(for: .event)
            .map { DeviceCalendar(id: $0.calendarIdentifier, title: $0.title, account: $0.source?.title ?? "") }
            .sorted { ($0.account, $0.title) < ($1.account, $1.title) }
    }

    public func events(from start: Date, to end: Date, calendarIDs: Set<String>) -> [DeviceEvent] {
        guard access() == .allowed else { return [] }
        let chosen = store.calendars(for: .event).filter { calendarIDs.contains($0.calendarIdentifier) }
        guard !chosen.isEmpty else { return [] }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: chosen)
        return store.events(matching: predicate).map(Self.deviceEvent)
    }

    public func events(externalID: String, calendarIDs: Set<String>) -> [DeviceEvent] {
        guard access() == .allowed else { return [] }
        return store.calendarItems(withExternalIdentifier: externalID).compactMap { item in
            guard let event = item as? EKEvent, let calendar = event.calendar,
                  calendarIDs.contains(calendar.calendarIdentifier) else { return nil }
            return Self.deviceEvent(event)
        }
    }

    private static func deviceEvent(_ event: EKEvent) -> DeviceEvent {
        var originalStart = event.occurrenceDate ?? (event.hasRecurrenceRules ? event.startDate : nil)
        if event.isAllDay, let original = originalStart {
            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = .gmt
            originalStart = CalendarDay(original, in: .current).start(in: utc)
        }
        return DeviceEvent(
            id: "\(event.eventIdentifier ?? "")-\(event.startDate.timeIntervalSince1970)",
            title: event.title ?? "",
            location: event.location ?? "",
            notes: event.notes ?? "",
            start: event.startDate,
            end: event.endDate,
            isAllDay: event.isAllDay,
            calendarTitle: event.calendar?.title ?? "", externalID: event.calendarItemExternalIdentifier,
            timeZoneID: event.timeZone?.identifier, originalStart: originalStart
        )
    }
}
