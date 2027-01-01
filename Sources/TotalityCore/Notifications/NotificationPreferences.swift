import Foundation

/// The Notifications page's choices (issue 232). They stay on this device: each phone may want its own
/// quiet hours, and nothing here is worth sending anywhere.
public struct NotificationPreferences: Codable, Equatable, Sendable {
    public enum Grouping: String, Codable, Sendable, CaseIterable, Identifiable {
        /// One stack per module.
        case module
        /// One stack per chat, post or mail conversation.
        case thread
        /// iOS groups them as it likes.
        case off

        public var id: String { rawValue }
        public var name: String {
            switch self {
            case .module: "By module"
            case .thread: "By chat or post"
            case .off: "Off"
            }
        }
    }

    /// The six top-level notification categories (NOTE-01).
    public enum TopGroup: String, CaseIterable, Identifiable, Sendable {
        case messages, social, mail, calendarAndTasks, health, clockAndWeather

        public var id: String { rawValue }
        public var name: String {
            switch self {
            case .messages: "Messages & calls"
            case .social: "Social"
            case .mail: "Mail"
            case .calendarAndTasks: "Calendar & Tasks"
            case .health: "Health"
            case .clockAndWeather: "Clock & Weather"
            }
        }
        public var systemImage: String {
            switch self {
            case .messages: "bubble.left.and.bubble.right"
            case .social: "person.2"
            case .mail: "envelope"
            case .calendarAndTasks: "calendar"
            case .health: "heart"
            case .clockAndWeather: "alarm"
            }
        }
        public var modules: [ModuleID] {
            switch self {
            case .messages: [.messages, .calls]
            case .social: [.social]
            case .mail: [.mail]
            case .calendarAndTasks: [.calendar, .tasks]
            case .health: [.health]
            case .clockAndWeather: [.clock, .weather]
            }
        }
    }

    /// Plain, complete explanation of everything that breaks through quiet hours (NOTE-02, GAP-74).
    public static let quietHoursNote = "Alerts arrive quietly in Notification Center with no sound or banner. Alarms, timers, task reminders and severe weather warnings still ring through quiet hours."

    /// Modules turned off entirely.
    public var modulesOff: Set<ModuleID> = []
    /// Kinds switched away from where they start: off for ones that start on, on for ones that start off.
    public var flipped: Set<String> = []
    public var quietHoursOn = false
    /// Minutes after midnight. Start after end means quiet runs past midnight.
    public var quietStart = 22 * 60
    public var quietEnd = 7 * 60
    public var closeFriendsBreakThrough = false
    /// Fixed at "by chat or post" (NOTE-03). Kept as a field so older saved preferences decode cleanly.
    public var grouping: Grouping = .thread
    /// Show text from encrypted content in alerts. Off, they say only who it's from.
    public var showsPrivateText = true
    public var badgesOff: Set<ModuleID> = []
    /// What new calendar events start with, and when all-day alerts ring.
    public var calendarAlerts = CalendarAlertDefaults()

    public init() {}

    /// Choices saved before a field existed keep working: each is read only when it's there.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        modulesOff = try c.decodeIfPresent(Set<ModuleID>.self, forKey: .modulesOff) ?? []
        flipped = try c.decodeIfPresent(Set<String>.self, forKey: .flipped) ?? []
        quietHoursOn = try c.decodeIfPresent(Bool.self, forKey: .quietHoursOn) ?? false
        quietStart = try c.decodeIfPresent(Int.self, forKey: .quietStart) ?? 22 * 60
        quietEnd = try c.decodeIfPresent(Int.self, forKey: .quietEnd) ?? 7 * 60
        closeFriendsBreakThrough = try c.decodeIfPresent(Bool.self, forKey: .closeFriendsBreakThrough) ?? false
        grouping = try c.decodeIfPresent(Grouping.self, forKey: .grouping) ?? .thread
        showsPrivateText = try c.decodeIfPresent(Bool.self, forKey: .showsPrivateText) ?? true
        badgesOff = try c.decodeIfPresent(Set<ModuleID>.self, forKey: .badgesOff) ?? []
        calendarAlerts = try c.decodeIfPresent(CalendarAlertDefaults.self, forKey: .calendarAlerts) ?? CalendarAlertDefaults()
    }

    public func isOn(_ kind: NotificationKind) -> Bool {
        guard !modulesOff.contains(kind.module) else { return false }
        return kind.startsOn != flipped.contains(kind.id)
    }

    public mutating func set(_ kind: NotificationKind, on: Bool) {
        if on == kind.startsOn { flipped.remove(kind.id) } else { flipped.insert(kind.id) }
    }

    public func isOn(_ module: ModuleID) -> Bool { !modulesOff.contains(module) }

    public mutating func set(_ module: ModuleID, on: Bool) {
        if on { modulesOff.remove(module) } else { modulesOff.insert(module) }
    }

    public func badges(_ module: ModuleID) -> Bool { isOn(module) && !badgesOff.contains(module) }

    public mutating func setBadges(_ module: ModuleID, on: Bool) {
        if on { badgesOff.remove(module) } else { badgesOff.insert(module) }
    }

    /// Whether `date` falls in quiet hours, read on this phone's clock.
    public func isQuiet(at date: Date, in calendar: Calendar = .autoupdatingCurrent) -> Bool {
        guard quietHoursOn, quietStart != quietEnd else { return false }
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        if quietStart < quietEnd { return minute >= quietStart && minute < quietEnd }
        return minute >= quietStart || minute < quietEnd
    }
}

/// Where this device keeps its choices.
public final class NotificationSettingsStore: @unchecked Sendable {
    /// Kept in the app group, so the notification extension words alerts with the same choices.
    public static let shared: NotificationSettingsStore = {
        SharedContainer.adopt("notifications.preferences")
        return NotificationSettingsStore(defaults: SharedContainer.defaults)
    }()
    private let defaults: UserDefaults
    private let key: String
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard, key: String = "notifications.preferences") {
        self.defaults = defaults
        self.key = key
    }

    public var current: NotificationPreferences {
        get {
            lock.withLock {
                guard let data = defaults.data(forKey: key) else { return NotificationPreferences() }
                return (try? JSONDecoder().decode(NotificationPreferences.self, from: data)) ?? NotificationPreferences()
            }
        }
        set {
            lock.withLock { defaults.set(try? JSONEncoder().encode(newValue), forKey: key) }
        }
    }
}

/// What one alert looks like once the choices are applied, before it becomes an iOS notification. Kept
/// apart from iOS so every rule can be tested.
public struct PlannedAlert: Equatable, Sendable {
    public let identifier: String
    public let title: String
    public let subtitle: String
    public let body: String
    /// Quiet hours: it arrives in Notification Centre with no sound and no banner.
    public let isQuiet: Bool
    public let thread: String
    public let category: String
    public let userInfo: [String: String]

    /// Nil when the person turned this kind off.
    public static func plan(
        _ note: AppNotification, preferences: NotificationPreferences, now: Date, calendar: Calendar = .autoupdatingCurrent,
        owner: String? = nil
    ) -> PlannedAlert? {
        guard preferences.isOn(note.kind) else { return nil }
        let quiet = note.isQuiet
            || preferences.isQuiet(at: now, in: calendar) && !(note.fromCloseFriend && preferences.closeFriendsBreakThrough)
        let thread = note.target.module.rawValue + "." + note.thread
        let body = note.isPrivate && !preferences.showsPrivateText ? "" : note.body
        var userInfo = note.target.userInfo
        if let owner { userInfo["totality.owner"] = owner }
        return PlannedAlert(
            identifier: "totality." + note.id, title: note.title,
            subtitle: note.subtitle ?? NotificationWording.subtitle(for: note.target.module), body: body, isQuiet: quiet, thread: thread,
            category: category(for: note.actions), userInfo: userInfo
        )
    }

    /// iOS knows each set of buttons by a category. These are all the sets any module uses.
    public static let categories: [[NotificationAction]] = [
        [], [.reply, .markRead], [.markRead], [.approve], [.done, .snoozeShort, .snoozeMorning], [.snoozeTen, .open],
    ]

    public static func category(for actions: [NotificationAction]) -> String {
        actions.isEmpty ? "totality.open" : "totality." + actions.map(\.rawValue).joined(separator: "+")
    }
}
