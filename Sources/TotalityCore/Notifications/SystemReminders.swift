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

/// Decision B6: priority order when iOS's 64 pending-alert limit is full.
/// Canonical single source of truth shared by `PendingAlertBudget` and `AlertBudget` (NOTE-08, BG-05).
public enum AlertPriority: Int, Comparable, Sendable, CaseIterable {
    case clockAlarm = 0
    case calendar = 1
    case tasks = 2
    case health = 3
    case askReminder = 4
    case other = 5

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    /// Infers priority from a scheduled notification identifier prefix.
    public static func forIdentifier(_ identifier: String) -> Self {
        if identifier.hasPrefix("clock.") || identifier.hasPrefix("alarm.") { return .clockAlarm }
        // A snoozed alert was asked for a moment ago, so it stays with the events it came from.
        if identifier.hasPrefix("calendar.") || identifier.hasPrefix("groupCalendar.")
            || identifier.hasPrefix(NotificationHub.snoozePrefix) { return .calendar }
        // Remind me is a reminder the person set, like a task's.
        if identifier.hasPrefix("tasks.") || identifier.hasPrefix("task.") || identifier.hasPrefix(RemindMe.prefix) { return .tasks }
        if identifier.hasPrefix("health.") { return .health }
        if identifier.hasPrefix("ask.") || identifier.hasPrefix("ai.") { return .askReminder }
        return .other
    }

    /// Maps a module directly to its B6 alert priority.
    public static func forModule(_ module: ModuleID) -> Self {
        switch module {
        case .clock: .clockAlarm
        case .calendar: .calendar
        case .tasks, .reader, .messages, .mail, .social: .tasks
        case .health: .health
        case .ai: .askReminder
        default: .other
        }
    }
}

public enum PendingAlertBudget {
    public static let systemLimit = 64

    /// Allocation result exposing both scheduled reminders and how many had to wait (NOTE-08).
    public struct Allocation: Equatable, Sendable {
        public let scheduled: [PlannedReminder]
        public let deferred: [PlannedReminder]
        public var deferredCount: Int { deferred.count }
    }

    public static func available(replacing prefix: String, pending: [String]) -> Int {
        guard !prefix.isEmpty else { return 0 }
        let mine = AlertPriority.forIdentifier(prefix)
        // Decision B6: lower-priority alerts never crowd out higher-priority ones.
        let blocking = pending.filter { id in
            !id.hasPrefix(prefix) && AlertPriority.forIdentifier(id) <= mine
        }.count
        return max(0, systemLimit - blocking)
    }

    /// Which alerts to take off so `count` more of `prefix`'s fit in iOS's 64: the lowest priority first,
    /// and the latest to ring first among equals. Never its own, or one of the same or higher priority.
    static func evictions(for count: Int, prefix: String, pending: [PendingNotificationInfo]) -> [String] {
        let over = pending.filter { !$0.identifier.hasPrefix(prefix) }.count + count - systemLimit
        guard over > 0 else { return [] }
        let mine = AlertPriority.forIdentifier(prefix)
        return pending
            .filter { !$0.identifier.hasPrefix(prefix) && AlertPriority.forIdentifier($0.identifier) > mine }
            .sorted {
                let (left, right) = (AlertPriority.forIdentifier($0.identifier), AlertPriority.forIdentifier($1.identifier))
                return left != right ? left > right : ($0.fireDate ?? .distantFuture) > ($1.fireDate ?? .distantFuture)
            }
            .prefix(over).map(\.identifier)
    }

    private final class EvictionTracker: @unchecked Sendable {
        private let lock = NSLock()
        private var counts: [String: Int] = [:]

        func count(for prefix: String) -> Int {
            lock.withLock { counts[prefix] ?? 0 }
        }

        func clear(for prefix: String) {
            lock.withLock { _ = counts.removeValue(forKey: prefix) }
        }

        func reset() {
            lock.withLock { counts.removeAll() }
        }

        func record(_ evicted: [String]) -> [String: Int] {
            lock.withLock {
                var deltas: [String: Int] = [:]
                for id in evicted {
                    let owner = PendingAlertBudget.ownerPrefix(for: id)
                    counts[owner, default: 0] += 1
                    deltas[owner, default: 0] += 1
                }
                return deltas
            }
        }
    }

    private static let evictionsTracker = EvictionTracker()

    /// Best-effort owner prefix for tracking evicted alerts across modules (NOTE-08).
    public static func ownerPrefix(for identifier: String) -> String {
        for known in ["clock.", "alarm.", "calendar.", "groupCalendar.", "tasks.", "task.", "health.", "ask.", "ai.", RemindMe.prefix, NotificationHub.snoozePrefix] {
            if identifier.hasPrefix(known) { return known }
        }
        return identifier.split(separator: ".").first.map { "\($0)." } ?? "other."
    }

    public static func evictedCount(for prefix: String) -> Int {
        evictionsTracker.count(for: prefix)
    }

    public static func clearEvicted(for prefix: String) {
        evictionsTracker.clear(for: prefix)
    }

    public static func resetEvictions() {
        evictionsTracker.reset()
    }

    /// Call before adding `count` alerts under `prefix`. iOS drops what's past its limit without saying
    /// which, so the lower-priority ones give way here, and their owners' deferred counts update immediately.
    @discardableResult
    public static func makeRoom(
        for count: Int, prefix: String, backend: any NotificationCenterBackend = DefaultNotificationCenterBackend.shared,
        onEvicted: (@MainActor @Sendable ([String: Int]) -> Void)? = nil
    ) async -> [String] {
        guard count > 0 else { return [] }
        let evicted = evictions(for: count, prefix: prefix, pending: await backend.pendingRequests())
        guard !evicted.isEmpty else { return [] }
        backend.removePending(identifiers: evicted)
        let deltas = evictionsTracker.record(evicted)
        if let onEvicted {
            await onEvicted(deltas)
        } else {
            await MainActor.run {
                for (owner, delta) in deltas {
                    NotificationHub.shared.recordDeferredCount(prefix: owner, count: NotificationHub.shared.deferredByPrefix[owner, default: 0] + delta)
                }
            }
        }
        return evicted
    }

    /// Allocates reminders by B6 priority first, then earliest fireDate, returning both scheduled and deferred lists.
    public static func allocate(_ reminders: [PlannedReminder], limit: Int = systemLimit) -> Allocation {
        let cap = max(0, limit)
        let sorted = reminders.sorted { lhs, rhs in
            let lp = AlertPriority.forIdentifier(lhs.id)
            let rp = AlertPriority.forIdentifier(rhs.id)
            if lp != rp { return lp < rp }
            return lhs.fireDate < rhs.fireDate
        }
        return Allocation(
            scheduled: Array(sorted.prefix(cap)),
            deferred: Array(sorted.dropFirst(cap))
        )
    }

    /// Keeps up to `limit` reminders ordered by B6 priority first, then earliest fireDate.
    public static func prioritize(_ reminders: [PlannedReminder], limit: Int = systemLimit) -> [PlannedReminder] {
        allocate(reminders, limit: limit).scheduled
    }
}

/// Summary of a pending OS notification request used to scope removal without touching another account's alerts.
public struct PendingNotificationInfo: Sendable, Equatable {
    public let identifier: String
    public let owner: String?
    public let session: String?
    /// When it next rings, if iOS says.
    public let fireDate: Date?

    public init(identifier: String, owner: String?, session: String?, fireDate: Date? = nil) {
        self.identifier = identifier
        self.owner = owner
        self.session = session
        self.fireDate = fireDate
    }
}

/// Minimal local-notification center surface used by device reminder schedulers so session races can be
/// exercised deterministically without a host app bundle.
public protocol NotificationCenterBackend: Sendable {
    func pendingRequests() async -> [PendingNotificationInfo]
    func removePending(identifiers: [String])
    func removeMatching(identifier: String, expectedOwner: String?, expectedSession: String?) async
    func isAuthorized() async -> Bool
    func add(_ request: UNNotificationRequest) async throws
}

public struct DefaultNotificationCenterBackend: NotificationCenterBackend {
    public static let shared = DefaultNotificationCenterBackend()
    public static let sessionUserInfoKey = "totality.session"
    private init() {}

    public func pendingRequests() async -> [PendingNotificationInfo] {
        await UNUserNotificationCenter.current().pendingNotificationRequests().map { request in
            PendingNotificationInfo(
                identifier: request.identifier,
                owner: NotificationTarget(userInfo: request.content.userInfo)?.owner,
                session: request.content.userInfo[Self.sessionUserInfoKey] as? String,
                fireDate: (request.trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate()
                    ?? (request.trigger as? UNTimeIntervalNotificationTrigger)?.nextTriggerDate()
            )
        }
    }

    public func removePending(identifiers: [String]) {
        guard !identifiers.isEmpty else { return }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    public func removeMatching(identifier: String, expectedOwner: String?, expectedSession: String?) async {
        func matches(id: String, userInfo: [AnyHashable: Any]) -> Bool {
            guard id == identifier else { return false }
            let actualSession = userInfo[Self.sessionUserInfoKey] as? String
            guard actualSession == expectedSession else { return false }
            return expectedSession != nil || NotificationTarget(userInfo: userInfo)?.owner == expectedOwner
        }
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        if pending.contains(where: { matches(id: $0.identifier, userInfo: $0.content.userInfo) }) {
            center.removePendingNotificationRequests(withIdentifiers: [identifier])
        }
        let delivered = await center.deliveredNotifications()
        if delivered.contains(where: { matches(id: $0.request.identifier, userInfo: $0.request.content.userInfo) }) {
            center.removeDeliveredNotifications(withIdentifiers: [identifier])
        }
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

    /// Selects pending alerts belonging to a departing account without touching a newly active account.
    public static func clearableDeparting(
        in pending: [PendingNotificationInfo],
        prefix: String,
        departingOwner: String?,
        activeOwner: String?,
        activeRevision: UUID
    ) -> [PendingNotificationInfo] {
        pending.filter { info in
            guard info.identifier.hasPrefix(prefix) else { return false }
            if let departingOwner {
                guard info.owner == departingOwner || (activeOwner == nil && info.owner == nil) else { return false }
                if activeOwner == departingOwner, info.session == activeRevision.uuidString { return false }
                return true
            }
            return activeOwner == nil
        }
    }

    /// Clears pending calendar alerts belonging to a departing account (including across rapid re-sign-in).
    public static func clearPending(
        groups: Bool = false,
        departingOwner: String?,
        backend: any NotificationCenterBackend = DefaultNotificationCenterBackend.shared,
        hub hubProvider: @escaping @MainActor @Sendable () -> NotificationHub = { @MainActor in NotificationHub.shared }
    ) async {
        let targetPrefix = prefix(groups: groups)
        let pending = await backend.pendingRequests()
        let targets = await MainActor.run { () -> [PendingNotificationInfo] in
            let hub = hubProvider()
            return clearableDeparting(
                in: pending,
                prefix: targetPrefix,
                departingOwner: departingOwner,
                activeOwner: hub.owner,
                activeRevision: hub.accountRevision
            )
        }
        await removeTargets(targets, backend: backend)
    }

    /// Clears alerts a departing account snoozed. They have identifiers of their own, so clearing the
    /// planned ones leaves them ringing.
    public static func clearSnoozed(
        departingOwner: String?,
        backend: any NotificationCenterBackend = DefaultNotificationCenterBackend.shared,
        hub hubProvider: @escaping @MainActor @Sendable () -> NotificationHub = { @MainActor in NotificationHub.shared }
    ) async {
        let pending = await backend.pendingRequests()
        let targets = await MainActor.run { () -> [PendingNotificationInfo] in
            let hub = hubProvider()
            return clearableDeparting(
                in: pending, prefix: NotificationHub.snoozePrefix, departingOwner: departingOwner,
                activeOwner: hub.owner, activeRevision: hub.accountRevision
            )
        }
        await removeTargets(targets, backend: backend)
    }

    /// Clears pending calendar alerts when Calendar is removed from Home for the active session.
    public static func clearPendingForHiddenModule(
        groups: Bool = false,
        expectedOwner: String?,
        expectedRevision: UUID,
        backend: any NotificationCenterBackend = DefaultNotificationCenterBackend.shared,
        hub hubProvider: @escaping @MainActor @Sendable () -> NotificationHub = { @MainActor in NotificationHub.shared }
    ) async {
        let targetPrefix = prefix(groups: groups)
        let stillSameSessionBefore = await MainActor.run {
            let hub = hubProvider()
            return hub.owner == expectedOwner && hub.accountRevision == expectedRevision
        }
        guard stillSameSessionBefore else { return }
        let pending = await backend.pendingRequests()
        let targets = await MainActor.run { () -> [PendingNotificationInfo] in
            let hub = hubProvider()
            guard hub.owner == expectedOwner, hub.accountRevision == expectedRevision else { return [] }
            return pending.filter { info in
                info.identifier.hasPrefix(targetPrefix) && (info.owner == expectedOwner || info.owner == nil)
            }
        }
        await removeTargets(targets, backend: backend)
    }

    static func removeTargets(_ targets: [PendingNotificationInfo], backend: any NotificationCenterBackend) async {
        for target in targets {
            await backend.removeMatching(identifier: target.identifier, expectedOwner: target.owner, expectedSession: target.session)
        }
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
        let pending = await backend.pendingRequests()
        let (stillOwner, allowedNow, preferences) = await MainActor.run {
            let hub = hubProvider()
            guard hub.owner == owner, hub.accountRevision == session.revision else {
                return (false, false, hub.preferences)
            }
            backend.removePending(identifiers: pending.map(\.identifier).filter { $0.hasPrefix(prefix) })
            return (true, hub.allows(NotificationHub.reminderKinds[1]), hub.preferences)
        }
        guard stillOwner, allowedNow else { return }
        let available = PendingAlertBudget.available(replacing: prefix, pending: pending.map(\.identifier))
        let allocation = PendingAlertBudget.allocate(
            Self.eligible(reminders, prefix: prefix, room: max(available, reminders.count), now: now()),
            limit: available
        )
        let selected = allocation.scheduled
        PendingAlertBudget.clearEvicted(for: prefix)
        await MainActor.run { hubProvider().recordDeferredCount(prefix: prefix, count: allocation.deferredCount) }
        await PendingAlertBudget.makeRoom(for: selected.count, prefix: prefix, backend: backend)
        for reminder in selected {
            let preAddAllowed = await MainActor.run {
                let hub = hubProvider()
                return hub.owner == owner && hub.accountRevision == session.revision && hub.allows(NotificationHub.reminderKinds[1])
            }
            guard preAddAllowed else { return }
            // The hub gives snoozes independent IDs. Group alerts must stay revocable by membership.
            let request = AlertRequest.make(
                id: reminder.id, title: reminder.title, from: NotificationWording.subtitle(for: .calendar), body: reminder.body, thread: "calendar",
                target: NotificationTarget(module: .calendar, kind: reminder.openItem == nil ? "day" : "event", item: reminder.openItem ?? "", owner: owner),
                category: PlannedAlert.category(for: groups ? [.open] : [.snoozeTen, .open]), at: reminder.fireDate,
                quiet: preferences.isQuiet(at: reminder.fireDate), session: session.revision
            )
            do {
                try await backend.add(request)
            } catch {
                continue
            }
            // Reconcile only this session's request in case a new account overwrote the same ID mid-await.
            let postAddAllowed = await MainActor.run {
                let hub = hubProvider()
                return hub.owner == owner && hub.accountRevision == session.revision && hub.allows(NotificationHub.reminderKinds[1])
            }
            if !postAddAllowed {
                await backend.removeMatching(identifier: reminder.id, expectedOwner: owner, expectedSession: session.revision.uuidString)
                return
            }
        }
    }
}
