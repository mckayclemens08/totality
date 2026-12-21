import Foundation
import UserNotifications

/// An alert the device will show. It holds the title and time and nothing else, because the
/// operating system keeps it outside Totality's encryption, including after delivery.
public struct PlannedReminder: Identifiable, Sendable, Equatable {
    public let id: String
    public let fireDate: Date
    public let title: String
    public let body: String
    /// What a tap opens: the occurrence's ID for Totality's events, nil for a Google event. Only an ID.
    public let openItem: String?

    public init(id: String, fireDate: Date, title: String, body: String, openItem: String?) {
        self.id = id
        self.fireDate = fireDate
        self.title = title
        self.body = body
        self.openItem = openItem
    }
}

public protocol ReminderScheduler: Sendable {
    func requestPermission() async -> Bool
    func replace(with reminders: [PlannedReminder]) async
}

public enum PendingAlertBudget {
    public static func available(replacing prefix: String, pending: [String]) -> Int {
        guard !prefix.isEmpty else { return 0 }
        return max(0, 64 - pending.filter { !$0.hasPrefix(prefix) }.count)
    }
}

public struct SystemReminders: ReminderScheduler {
    private let groups: Bool
    private var prefix: String { groups ? "groupCalendar." : "calendar." }

    private let owner: String?

    public init(owner: String? = nil, groups: Bool = false) {
        self.owner = owner
        self.groups = groups
    }

    public func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    /// Alerts are replaced as a set, so an edited or deleted event can't fire an old one.
    public func replace(with reminders: [PlannedReminder]) async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        center.removePendingNotificationRequests(
            withIdentifiers: pending.map(\.identifier).filter { $0.hasPrefix(prefix) }
        )
        // The Notifications page's switch for event alerts (issue 232).
        guard let owner else { return }
        let available = PendingAlertBudget.available(replacing: prefix, pending: pending.map(\.identifier))
        let eligible = reminders.filter { $0.id.hasPrefix(prefix) }.sorted { $0.fireDate < $1.fireDate }
        for reminder in eligible.prefix(available) {
            let (allowed, preferences) = await MainActor.run {
                let hub = NotificationHub.shared
                return (hub.owner == owner && hub.allows(NotificationHub.reminderKinds[1]), hub.preferences)
            }
            guard allowed else { return }
            let content = UNMutableNotificationContent()
            content.title = reminder.title
            content.subtitle = NotificationWording.subtitle(for: .calendar)
            content.body = reminder.body
            // The hub gives snoozes independent IDs. Group alerts must stay revocable by membership.
            content.categoryIdentifier = PlannedAlert.category(for: groups ? [.open] : [.snoozeTen, .open])
            content.userInfo = NotificationTarget(module: .calendar, kind: reminder.openItem == nil ? "day" : "event", item: reminder.openItem ?? "", owner: owner).userInfo
            content.threadIdentifier = "calendar"
            // Quiet hours still apply: it arrives in Notification Centre with no sound.
            if preferences.isQuiet(at: reminder.fireDate) {
                content.interruptionLevel = .passive
            } else {
                content.sound = .default
                // An event's alert comes through Focus; quiet hours above still keep it silent.
                content.interruptionLevel = .timeSensitive
            }
            let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: reminder.fireDate)
            let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            try? await center.add(UNNotificationRequest(identifier: reminder.id, content: content, trigger: trigger))
        }
    }
}
