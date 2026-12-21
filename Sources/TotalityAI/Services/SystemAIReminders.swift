import Foundation
import TotalityCore
import UserNotifications

/// Ask's due-review and follow-up alerts, as local notifications on this iPhone. The text says what's due,
/// never the message itself; opening Ask shows the review card.
public struct SystemAIReminders: AIReminderScheduling {
    /// The signed-in account, so a tap opens Ask only for the account that set the reminder.
    private let owner: String?

    public init(owner: String? = nil) {
        self.owner = owner
    }

    /// Future reminders matching Ask's identifier prefix, soonest first within the available budget.
    static func eligible(_ reminders: [AIPlannedReminder], room: Int, now: Date) -> [AIPlannedReminder] {
        guard room > 0 else { return [] }
        return Array(
            reminders
                .filter { $0.fireDate > now && $0.id.hasPrefix(AIReminderPlanner.prefix) }
                .sorted { $0.fireDate < $1.fireDate }
                .prefix(room)
        )
    }

    public func replace(with reminders: [AIPlannedReminder]) async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier).filter { $0.hasPrefix(AIReminderPlanner.prefix) })
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
        guard let owner else { return }
        let room = PendingAlertBudget.available(replacing: AIReminderPlanner.prefix, pending: pending.map(\.identifier))
        let now = Date()
        for reminder in Self.eligible(reminders, room: room, now: now) {
            let (stillAllowed, preferences) = await MainActor.run {
                let hub = NotificationHub.shared
                return (hub.owner == owner && hub.preferences.isOn(.ai), hub.preferences)
            }
            guard stillAllowed else { return }
            let content = UNMutableNotificationContent()
            content.title = reminder.title
            content.body = reminder.body
            if preferences.isQuiet(at: reminder.fireDate) { content.interruptionLevel = .passive }
            else { content.sound = .default }
            content.threadIdentifier = "ai"
            content.userInfo = NotificationTarget(module: .ai, kind: "schedule", item: reminder.id, owner: owner).userInfo
            let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: reminder.fireDate)
            let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            try? await center.add(UNNotificationRequest(identifier: reminder.id, content: content, trigger: trigger))
        }
    }
}
