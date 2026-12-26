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
    nonisolated public static let thread = "remindme"
    nonisolated public static let titleLimit = 200
    /// iOS keeps 64 pending alerts for the whole app; Remind me takes at most this many of them.
    nonisolated public static let limit = 30

    public enum Phase: Equatable, Sendable { case closed, ready, failed }

    public private(set) var items: [RemindMeItem] = []
    public private(set) var phase: Phase = .closed
    /// Set when a damaged list was put aside and a fresh one started.
    public private(set) var notice: String?

    @ObservationIgnored private var owner: String?
    @ObservationIgnored private var folder: URL
    @ObservationIgnored private var alerts: any RemindMeAlerts
    @ObservationIgnored private let now: @Sendable () -> Date
    /// Device alert updates run one after another, so a stale list never lands after a newer one.
    @ObservationIgnored private var alertWork: Task<Void, Never>?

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

    /// Opens this account's reminders off the main thread so opening settings or Tasks doesn't block UI.
    public func openAsync(owner: String) async {
        guard self.owner != owner || phase != .ready else { return }
        self.owner = owner
        notice = nil
        let url = file(for: owner)
        enum LoadResult { case missing, loaded([RemindMeItem]), damaged, failed }
        let result: LoadResult = await Task.detached(priority: .userInitiated) {
            if !FileManager.default.fileExists(atPath: url.path) { return .missing }
            guard let data = try? Data(contentsOf: url) else { return .failed }
            if let decoded = try? JSONDecoder().decode([RemindMeItem].self, from: data) { return .loaded(decoded) }
            let aside = url.deletingPathExtension().appendingPathExtension("damaged")
            try? FileManager.default.removeItem(at: aside)
            try? FileManager.default.moveItem(at: url, to: aside)
            return .damaged
        }.value
        guard self.owner == owner else { return }
        switch result {
        case .missing:
            items = []
            phase = .ready
        case .loaded(let decoded):
            items = decoded
            phase = .ready
        case .damaged:
            items = []
            notice = "Some reminders couldn’t be read. New ones will work."
            phase = .ready
        case .failed:
            items = []
            phase = .failed
            return
        }
        let current = now()
        if items.contains(where: { $0.fireDate <= current }) {
            items.removeAll { $0.fireDate <= current }
            try? save()
        }
        updateAlerts(owner: owner)
    }

    /// Opens this account's reminders. Ones whose time has passed are dropped.
    public func open(owner: String) {
        guard self.owner != owner || phase != .ready else { return }
        self.owner = owner
        notice = nil
        let url = file(for: owner)
        if !FileManager.default.fileExists(atPath: url.path) {
            items = []
            phase = .ready
        } else if let data = try? Data(contentsOf: url) {
            if let decoded = try? JSONDecoder().decode([RemindMeItem].self, from: data) {
                items = decoded
            } else {
                // Unreadable: kept beside it, not overwritten, and a fresh list starts.
                let aside = url.deletingPathExtension().appendingPathExtension("damaged")
                try? FileManager.default.removeItem(at: aside)
                try? FileManager.default.moveItem(at: url, to: aside)
                items = []
                notice = "Some reminders couldn’t be read. New ones will work."
            }
            phase = .ready
        } else {
            // Locked or unreadable right now: try again next time.
            items = []
            phase = .failed
            return
        }
        let current = now()
        if items.contains(where: { $0.fireDate <= current }) {
            items.removeAll { $0.fireDate <= current }
            try? save()
        }
        updateAlerts(owner: owner)
    }

    /// Signs out: the list leaves memory and its alerts are taken off the device.
    public func close() {
        let leaving = owner
        owner = nil
        items = []
        phase = .closed
        notice = nil
        updateAlerts(owner: leaving)
    }

    /// Quiet hours changed: alerts already set follow them.
    public func alertSwitchesChanged() {
        guard phase == .ready, let owner else { return }
        updateAlerts(owner: owner)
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
        updateAlerts(owner: owner)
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
        updateAlerts(owner: owner)
    }

    private func save() throws {
        guard let owner else { throw RemindMeError.unavailable }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Titles stay on this iPhone: the folder is left out of iCloud and computer backups.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var excluded = folder
        try? excluded.setResourceValues(values)
        let data = try JSONEncoder().encode(items)
        #if os(iOS)
        try data.write(to: file(for: owner), options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: file(for: owner), options: .atomic)
        #endif
    }

    private func updateAlerts(owner: String?) {
        let items = owner == nil || self.owner == nil ? [] : upcoming
        let previous = alertWork
        alertWork = Task { [alerts] in
            await previous?.value
            await alerts.replace(with: items, owner: owner)
        }
    }

    /// Waits for alert updates already started, for tests.
    func settled() async { await alertWork?.value }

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
            try? await center.add(AlertRequest.make(
                id: item.alertID, title: item.title, from: "Reminder", body: item.source, thread: RemindMe.thread, target: item.target,
                category: PlannedAlert.category(for: [.snoozeTen, .open]), at: item.fireDate, quiet: preferences.isQuiet(at: item.fireDate)
            ))
        }
    }
}
