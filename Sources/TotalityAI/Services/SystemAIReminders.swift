import Foundation
import TotalityCore
import UserNotifications

/// Ask's due-review and follow-up alerts, as local notifications on this iPhone. The text says what's due,
/// never the message itself; opening Ask shows the review card.
public struct SystemAIReminders: AIReminderScheduling {
    /// The signed-in account, so a tap opens Ask only for the account that set the reminder.
    private let owner: String?
    private let backend: any NotificationCenterBackend
    private let hubProvider: @MainActor @Sendable () -> NotificationHub
    private let now: @Sendable () -> Date

    public init(owner: String? = nil) {
        self.owner = owner
        self.backend = DefaultNotificationCenterBackend.shared
        self.hubProvider = { @MainActor in NotificationHub.shared }
        self.now = Date.init
    }

    init(
        owner: String? = nil,
        backend: any NotificationCenterBackend,
        hub: @escaping @MainActor @Sendable () -> NotificationHub = { @MainActor in NotificationHub.shared },
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.owner = owner
        self.backend = backend
        self.hubProvider = hub
        self.now = now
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

    /// Clears pending Ask reminders only when the active session revision is still departing or signed out.
    public static func clearPending(
        expectedRevision: UUID? = nil,
        backend: any NotificationCenterBackend = DefaultNotificationCenterBackend.shared,
        hub hubProvider: @escaping @MainActor @Sendable () -> NotificationHub = { @MainActor in NotificationHub.shared }
    ) async {
        @MainActor func matches(_ hub: NotificationHub) -> Bool {
            hub.owner == nil && (expectedRevision == nil || hub.accountRevision == expectedRevision)
        }
        guard await MainActor.run(body: { matches(hubProvider()) }) else { return }
        let pending = await backend.pendingIdentifiers()
        guard await MainActor.run(body: { matches(hubProvider()) }) else { return }
        backend.removePending(identifiers: pending.filter { $0.hasPrefix(AIReminderPlanner.prefix) })
    }

    public func replace(with reminders: [AIPlannedReminder]) async {
        guard let owner else { return }
        let revision = await MainActor.run { () -> UUID? in
            let hub = hubProvider()
            return hub.owner == owner ? hub.accountRevision : nil
        }
        guard let revision else { return }
        let pending = await backend.pendingIdentifiers()
        let authorized = await backend.isAuthorized()
        let (stillOwner, enabledNow) = await MainActor.run {
            let hub = hubProvider()
            return (hub.owner == owner && hub.accountRevision == revision, hub.preferences.isOn(.ai))
        }
        guard stillOwner else { return }
        backend.removePending(identifiers: pending.filter { $0.hasPrefix(AIReminderPlanner.prefix) })
        guard authorized, enabledNow else { return }
        let room = PendingAlertBudget.available(replacing: AIReminderPlanner.prefix, pending: pending)
        for reminder in Self.eligible(reminders, room: room, now: now()) {
            let (stillAllowed, preferences) = await MainActor.run {
                let hub = hubProvider()
                return (hub.owner == owner && hub.accountRevision == revision && hub.preferences.isOn(.ai), hub.preferences)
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
            do {
                try await backend.add(UNNotificationRequest(identifier: reminder.id, content: content, trigger: trigger))
            } catch {
                continue
            }
            let postAddAllowed = await MainActor.run {
                let hub = hubProvider()
                return hub.owner == owner && hub.accountRevision == revision && hub.preferences.isOn(.ai)
            }
            if !postAddAllowed {
                backend.removePending(identifiers: [reminder.id])
                backend.removeDelivered(identifiers: [reminder.id])
                return
            }
        }
    }
}
