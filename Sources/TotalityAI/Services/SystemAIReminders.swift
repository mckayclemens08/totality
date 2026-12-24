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

    /// Clears pending Ask reminders owned by the departing account without touching a newly active account.
    public static func clearPending(
        departingOwner: String?,
        backend: any NotificationCenterBackend = DefaultNotificationCenterBackend.shared,
        hub hubProvider: @escaping @MainActor @Sendable () -> NotificationHub = { @MainActor in NotificationHub.shared }
    ) async {
        let pending = await backend.pendingRequests()
        let targets = await MainActor.run { () -> [PendingNotificationInfo] in
            let hub = hubProvider()
            return SystemReminders.clearableDeparting(
                in: pending,
                prefix: AIReminderPlanner.prefix,
                departingOwner: departingOwner,
                activeOwner: hub.owner,
                activeRevision: hub.accountRevision
            )
        }
        for target in targets {
            await backend.removeMatching(identifier: target.identifier, expectedOwner: target.owner, expectedSession: target.session)
        }
    }

    public func replace(with reminders: [AIPlannedReminder]) async {
        guard let owner else { return }
        let revision = await MainActor.run { () -> UUID? in
            let hub = hubProvider()
            return hub.owner == owner ? hub.accountRevision : nil
        }
        guard let revision else { return }
        let pending = await backend.pendingRequests()
        let authorized = await backend.isAuthorized()
        let (stillOwner, enabledNow) = await MainActor.run {
            let hub = hubProvider()
            guard hub.owner == owner, hub.accountRevision == revision else {
                return (false, false)
            }
            backend.removePending(identifiers: pending.map(\.identifier).filter { $0.hasPrefix(AIReminderPlanner.prefix) })
            return (true, hub.preferences.isOn(.ai))
        }
        guard stillOwner, authorized, enabledNow else { return }
        let room = PendingAlertBudget.available(replacing: AIReminderPlanner.prefix, pending: pending.map(\.identifier))
        for reminder in Self.eligible(reminders, room: room, now: now()) {
            let (stillAllowed, preferences) = await MainActor.run {
                let hub = hubProvider()
                return (hub.owner == owner && hub.accountRevision == revision && hub.preferences.isOn(.ai), hub.preferences)
            }
            guard stillAllowed else { return }
            let request = AlertRequest.make(
                id: reminder.id, title: reminder.title, from: NotificationWording.subtitle(for: .ai), body: reminder.body, thread: "ai",
                target: NotificationTarget(module: .ai, kind: "schedule", item: reminder.id, owner: owner), at: reminder.fireDate,
                quiet: preferences.isQuiet(at: reminder.fireDate), session: revision
            )
            do {
                try await backend.add(request)
            } catch {
                continue
            }
            let postAddAllowed = await MainActor.run {
                let hub = hubProvider()
                return hub.owner == owner && hub.accountRevision == revision && hub.preferences.isOn(.ai)
            }
            if !postAddAllowed {
                await backend.removeMatching(identifier: reminder.id, expectedOwner: owner, expectedSession: revision.uuidString)
                return
            }
        }
    }
}
