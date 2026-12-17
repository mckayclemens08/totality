import Foundation
import Observation
import UserNotifications

/// One "Remind me" on an email, message, post or document: the alert brings the item back at a chosen time.
public struct RemindMeItem: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    /// What a tap opens, through the module's own notification route. Only IDs.
    public var target: NotificationTarget
    public var title: String
    /// Where it's from, like "Mail · Ana Reyes".
    public var source: String
    public var fireDate: Date
    public var created: Date

    public init(id: UUID = UUID(), target: NotificationTarget, title: String, source: String, fireDate: Date, created: Date = Date()) {
        self.id = id
        self.target = target
        self.title = String(title.prefix(RemindMe.titleLimit))
        self.source = String(source.prefix(RemindMe.titleLimit))
        self.fireDate = fireDate
        self.created = created
    }

    /// The alert's ID. The hub snoozes alerts with this prefix like Calendar's.
    var alertID: String { RemindMe.prefix + id.uuidString.lowercased() }
}

/// Puts the alert on the device. A protocol so tests don't touch the real notification center.
public protocol RemindMeAlerts: Sendable {
    func replace(with items: [RemindMeItem], owner: String?) async
}

/// Reminders set with Remind me, kept on this iPhone for the signed-in account, with their alerts.
@MainActor
@Observable
public final class RemindMe {
    public static let shared = RemindMe()
    nonisolated public static let prefix = "remindme."
    nonisolated public static let titleLimit = 200
    /// iOS keeps 64 pending alerts for the whole app; Remind me takes at most this many of them.
    nonisolated public static let limit = 30

    public enum Phase: Equatable, Sendable { case closed, ready, failed }

    public private(set) var items: [RemindMeItem] = []
    public private(set) var phase: Phase = .closed

    @ObservationIgnored private var owner: String?
    @ObservationIgnored private var folder: URL
    @ObservationIgnored private var alerts: any RemindMeAlerts
    @ObservationIgnored private let now: @Sendable () -> Date

    public init(folder: URL = URL.applicationSupportDirectory.appending(path: "RemindMe", directoryHint: .isDirectory),
                alerts: any RemindMeAlerts = SystemRemindMeAlerts(), now: @escaping @Sendable () -> Date = { Date() }) {
        self.folder = folder
        self.alerts = alerts
        self.now = now
    }

    /// Upcoming reminders, soonest first.
    public var upcoming: [RemindMeItem] {
        let current = now()
        return items.filter { $0.fireDate > current }.sorted { $0.fireDate < $1.fireDate }
    }

    /// Opens this account's reminders. Ones whose time has passed are dropped.
    public func open(owner: String) {
        guard self.owner != owner || phase != .ready else { return }
        self.owner = owner
        do {
            let data = try Data(contentsOf: file(for: owner))
            items = try JSONDecoder().decode([RemindMeItem].self, from: data)
            phase = .ready
        } catch CocoaError.fileReadNoSuchFile {
            items = []
            phase = .ready
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            items = []
            phase = .ready
        } catch {
            items = []
            phase = .failed
            return
        }
        let current = now()
        if items.contains(where: { $0.fireDate <= current }) {
            items.removeAll { $0.fireDate <= current }
            try? save()
        }
        Task { await alerts.replace(with: upcoming, owner: owner) }
    }

    /// Signs out: the list leaves memory and its alerts are taken off the device.
    public func close() {
        let leaving = owner
        owner = nil
        items = []
        phase = .closed
        Task { await alerts.replace(with: [], owner: leaving) }
    }

    /// Wipes this account's reminders from the phone, for account deletion or sign-out with erase.
    public func erase(owner: String) {
        try? FileManager.default.removeItem(at: file(for: owner))
        if self.owner == owner { close() }
    }

    public func add(_ item: RemindMeItem) throws {
        guard phase == .ready, let owner else { throw RemindMeError.unavailable }
        guard item.fireDate > now() else { throw RemindMeError.past }
        var item = item
        // Taps are checked against the account that set the reminder.
        item.target = NotificationTarget(module: item.target.module, kind: item.target.kind, item: item.target.item, owner: owner)
        var next = items.filter { $0.id != item.id && $0.fireDate > now() }
        guard next.count < Self.limit else { throw RemindMeError.full }
        next.append(item)
        let earlier = items
        items = next
        do { try save() } catch {
            items = earlier
            throw RemindMeError.unavailable
        }
        Task { await alerts.replace(with: upcoming, owner: owner) }
    }

    public func reschedule(_ id: UUID, to date: Date) throws {
        guard var item = items.first(where: { $0.id == id }) else { throw RemindMeError.unavailable }
        item.fireDate = date
        try add(item)
    }

    public func remove(_ id: UUID) throws {
        guard phase == .ready, let owner else { throw RemindMeError.unavailable }
        let earlier = items
        items.removeAll { $0.id == id }
        do { try save() } catch {
            items = earlier
            throw RemindMeError.unavailable
        }
        Task { await alerts.replace(with: upcoming, owner: owner) }
    }

    private func save() throws {
        guard let owner else { throw RemindMeError.unavailable }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(items)
        #if os(iOS)
        try data.write(to: file(for: owner), options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: file(for: owner), options: .atomic)
        #endif
    }

    private func file(for owner: String) -> URL {
        // The account ID is opaque; only letters, digits and dashes reach the file name.
        let safe = owner.filter { $0.isLetter || $0.isNumber || $0 == "-" }
        return folder.appending(path: "\(safe.isEmpty ? "account" : safe).json")
    }
}

public enum RemindMeError: Error, LocalizedError, Equatable {
    case past, full, unavailable

    public var errorDescription: String? {
        switch self {
        case .past: "Choose a time that hasn’t passed."
        case .full: "You have \(RemindMe.limit) reminders set. Remove one to add another."
        case .unavailable: "Couldn’t save the reminder. Try again."
        }
    }
}

/// What a Remind me sheet is for.
public struct RemindMeDraft: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public let target: NotificationTarget
    public let title: String
    public let source: String

    public init(target: NotificationTarget, title: String, source: String) {
        self.target = target
        self.title = title
        self.source = source
    }
}

/// The device's alerts. The title and where it's from are shown on the lock screen, as Tasks' reminders are.
public struct SystemRemindMeAlerts: RemindMeAlerts {
    public init() {}

    public func replace(with items: [RemindMeItem], owner: String?) async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        center.removePendingNotificationRequests(
            withIdentifiers: pending.map(\.identifier).filter { $0.hasPrefix(RemindMe.prefix) }
        )
        let preferences = await MainActor.run { NotificationHub.shared.preferences }
        let others = pending.filter { !$0.identifier.hasPrefix(RemindMe.prefix) }.count
        for item in items.prefix(max(0, min(RemindMe.limit, 64 - others))) {
            let content = UNMutableNotificationContent()
            content.title = item.title
            content.subtitle = "Reminder"
            content.body = item.source
            content.categoryIdentifier = PlannedAlert.category(for: [.snoozeTen, .open])
            content.userInfo = item.target.userInfo
            content.threadIdentifier = "remindme"
            if preferences.isQuiet(at: item.fireDate) {
                content.interruptionLevel = .passive
            } else {
                content.sound = .default
                content.interruptionLevel = .timeSensitive
            }
            let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: item.fireDate)
            let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            try? await center.add(UNNotificationRequest(identifier: item.alertID, content: content, trigger: trigger))
        }
    }
}
