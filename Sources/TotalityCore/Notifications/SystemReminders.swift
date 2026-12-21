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

/// Minimal local-notification center surface used by device reminder schedulers so session races can be
/// exercised deterministically without a host app bundle.
public protocol NotificationCenterBackend: Sendable {
    func pendingIdentifiers() async -> [String]
    func removePending(identifiers: [String])
    func removeDelivered(identifiers: [String])
    func isAuthorized() async -> Bool
    func add(_ request: UNNotificationRequest) async throws
}

public struct DefaultNotificationCenterBackend: NotificationCenterBackend {
    public static let shared = DefaultNotificationCenterBackend()
    private init() {}

    public func pendingIdentifiers() async -> [String] {
        await UNUserNotificationCenter.current().pendingNotificationRequests().map(\.identifier)
    }

    public func removePending(identifiers: [String]) {
        guard !identifiers.isEmpty else { return }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    public func removeDelivered(identifiers: [String]) {
        guard !identifiers.isEmpty else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    public func isAuthorized() async -> Bool {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        return status == .authorized || status == .provisional
    }

    public func add(_ request: UNNotificationRequest) async throws {
        try await UNUserNotificationCenter.current().add(request)
    }
}

public struct SystemReminders: ReminderScheduler {
    private let groups: Bool
    private var prefix: String { Self.prefix(groups: groups) }
    private static func prefix(groups: Bool) -> String { groups ? "groupCalendar." : "calendar." }

    private let owner: String?
    private let backend: any NotificationCenterBackend
    private let hubProvider: @MainActor @Sendable () -> NotificationHub
    private let now: @Sendable () -> Date

    public init(owner: String? = nil, groups: Bool = false) {
        self.owner = owner
        self.groups = groups
        self.backend = DefaultNotificationCenterBackend.shared
        self.hubProvider = { @MainActor in NotificationHub.shared }
        self.now = Date.init
    }

    init(
        owner: String? = nil,
        groups: Bool = false,
        backend: any NotificationCenterBackend,
        hub: @escaping @MainActor @Sendable () -> NotificationHub = { @MainActor in NotificationHub.shared },
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.owner = owner
        self.groups = groups
        self.backend = backend
        self.hubProvider = hub
        self.now = now
    }

    /// Future calendar reminders matching this scheduler's prefix, soonest first within `room`.
    public static func eligible(_ reminders: [PlannedReminder], prefix: String, room: Int, now: Date) -> [PlannedReminder] {
        guard room > 0 else { return [] }
        return Array(
            reminders
                .filter { $0.id.hasPrefix(prefix) && $0.fireDate > now }
                .sorted { $0.fireDate < $1.fireDate }
                .prefix(room)
        )
    }

    /// Clears pending calendar alerts only if the active notification hub session still matches.
    public static func clearPending(
        groups: Bool = false,
        expectedOwner: String? = nil,
        expectedRevision: UUID? = nil,
        backend: any NotificationCenterBackend = DefaultNotificationCenterBackend.shared,
        hub hubProvider: @escaping @MainActor @Sendable () -> NotificationHub = { @MainActor in NotificationHub.shared }
    ) async {
        @MainActor func matchesSession(_ hub: NotificationHub) -> Bool {
            let ownerOK = expectedOwner == nil ? hub.owner == nil : hub.owner == expectedOwner
            let revisionOK = expectedRevision == nil || hub.accountRevision == expectedRevision
            return ownerOK && revisionOK
        }
        let stillMatchesBefore = await MainActor.run { matchesSession(hubProvider()) }
        guard stillMatchesBefore else { return }
        let pending = await backend.pendingIdentifiers()
        let stillMatchesAfter = await MainActor.run { matchesSession(hubProvider()) }
        guard stillMatchesAfter else { return }
        let targetPrefix = prefix(groups: groups)
        backend.removePending(identifiers: pending.filter { $0.hasPrefix(targetPrefix) })
    }

    public func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    /// Alerts are replaced as a set, so an edited or deleted event can't fire an old one.
    public func replace(with reminders: [PlannedReminder]) async {
        guard let owner else { return }
        let initialSession: (revision: UUID, valid: Bool)? = await MainActor.run {
            let hub = hubProvider()
            guard hub.owner == owner else { return nil }
            return (hub.accountRevision, true)
        }
        guard let session = initialSession else { return }
        let pending = await backend.pendingIdentifiers()
        let (stillOwner, allowedNow, preferences) = await MainActor.run {
            let hub = hubProvider()
            return (
                hub.owner == owner && hub.accountRevision == session.revision,
                hub.allows(NotificationHub.reminderKinds[1]),
                hub.preferences
            )
        }
        guard stillOwner else { return }
        backend.removePending(identifiers: pending.filter { $0.hasPrefix(prefix) })
        guard allowedNow else { return }
        let available = PendingAlertBudget.available(replacing: prefix, pending: pending)
        let selected = Self.eligible(reminders, prefix: prefix, room: available, now: now())
        for reminder in selected {
            let preAddAllowed = await MainActor.run {
                let hub = hubProvider()
                return hub.owner == owner && hub.accountRevision == session.revision && hub.allows(NotificationHub.reminderKinds[1])
            }
            guard preAddAllowed else { return }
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
            let request = UNNotificationRequest(identifier: reminder.id, content: content, trigger: trigger)
            do {
                try await backend.add(request)
            } catch {
                continue
            }
            // Reconcile after await in case sign-out or switch happened while iOS was adding the alert.
            let postAddAllowed = await MainActor.run {
                let hub = hubProvider()
                return hub.owner == owner && hub.accountRevision == session.revision && hub.allows(NotificationHub.reminderKinds[1])
            }
            if !postAddAllowed {
                backend.removePending(identifiers: [reminder.id])
                backend.removeDelivered(identifiers: [reminder.id])
                return
            }
        }
    }
}
