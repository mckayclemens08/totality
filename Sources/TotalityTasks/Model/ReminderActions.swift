import Foundation

/// Something done from a notification: Complete or Snooze, which works without opening the app.
public struct ReminderAction: Codable, Sendable, Equatable {
    public enum Kind: Codable, Sendable, Equatable {
        case complete
        case snooze(until: Date)
    }

    public let taskID: UUID
    public let kind: Kind
    public let at: Date

    public init(taskID: UUID, kind: Kind, at: Date) {
        self.taskID = taskID
        self.kind = kind
        self.at = at
    }

    /// The two fixed snooze lengths (owner, 2026-11-18): 15 minutes, or tomorrow at 9 AM.
    public enum Snooze: String, CaseIterable, Sendable {
        case fifteenMinutes = "task.snooze.15"
        case tomorrowMorning = "task.snooze.tomorrow"

        public var title: String {
            switch self {
            case .fifteenMinutes: "Snooze 15 minutes"
            case .tomorrowMorning: "Snooze until tomorrow, 9 AM"
            }
        }

        public func until(from now: Date, in calendar: Calendar) -> Date {
            switch self {
            case .fifteenMinutes:
                return now.addingTimeInterval(15 * 60)
            case .tomorrowMorning:
                return TaskDay(now, in: calendar).adding(days: 1, in: calendar).date(at: TaskReminder.morning, in: calendar)
            }
        }
    }

    public static let completeID = "task.complete"
    public static let category = "task.reminder"

    init?(taskID: UUID, response: String, at: Date, calendar: Calendar) {
        let kind: Kind
        if response == Self.completeID {
            kind = .complete
        } else if let snooze = Snooze(rawValue: response) {
            kind = .snooze(until: snooze.until(from: at, in: calendar))
        } else {
            return nil
        }
        self.init(taskID: taskID, kind: kind, at: at)
    }
}

/// Actions waiting for Tasks to open, stored by account so the app can save a tap while Tasks is sealed.
/// Each action contains a task ID, its kind and the tap time. Tasks applies it when its vault opens.
public final class ReminderActionQueue: @unchecked Sendable {
    private let file: URL?
    private let lock = NSLock()

    public static let shared = ReminderActionQueue()

    public init(file: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
        .appendingPathComponent("TaskReminderActions.json")) {
        self.file = file
    }

    func add(_ action: ReminderAction, owner: String) throws {
        try lock.withLock {
            var all = try read()
            all[owner, default: []].append(action)
            try write(all)
        }
    }

    func pending(for owner: String) throws -> [ReminderAction] {
        try lock.withLock { try read()[owner, default: []] }
    }

    /// Only remove an action after its change has been saved.
    func remove(_ action: ReminderAction, owner: String) throws {
        try lock.withLock {
            var all = try read()
            guard var actions = all[owner], let index = actions.firstIndex(of: action) else { return }
            actions.remove(at: index)
            all[owner] = actions.isEmpty ? nil : actions
            try write(all)
        }
    }

    private func read() throws -> [String: [ReminderAction]] {
        guard let file else { throw CocoaError(.fileNoSuchFile) }
        do {
            return try JSONDecoder().decode([String: [ReminderAction]].self, from: Data(contentsOf: file))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return [:]
        }
    }

    private func write(_ all: [String: [ReminderAction]]) throws {
        guard let file else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(all)
        #if os(iOS)
        try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: file, options: .atomic)
        #endif
    }
}

/// Whether reminders can ring on this iPhone.
public struct ReminderAccess: Equatable, Sendable {
    public enum Notifications: Sendable { case allowed, denied, notAsked }
    public enum Location: Sendable { case always, whileUsing, denied, notAsked }

    public var notifications: Notifications
    public var location: Location

    public init(notifications: Notifications = .notAsked, location: Location = .notAsked) {
        self.notifications = notifications
        self.location = location
    }

    /// A time reminder can ring.
    public var timeWorks: Bool { notifications != .denied }
    /// A place reminder can ring: it needs notifications and Always.
    public var placeWorks: Bool { notifications != .denied && (location == .always || location == .notAsked) }

    /// True when some reminder on the task can't ring, for the small bell with a slash.
    public func isPaused(_ task: TaskItem) -> Bool {
        task.reminders.contains { $0.isPlace ? !placeWorks : !timeWorks }
    }
}

/// What Tasks needs from the iPhone to ring reminders. The real one is `SystemTaskReminders`.
public protocol TaskReminderScheduling: Sendable {
    /// Replaces every Tasks notification and watched place, so an edited or finished task can't ring.
    func replace(with notifications: [PlannedTaskNotification], places: [PlannedPlace]) async
    func access() async -> ReminderAccess
    func requestNotifications() async -> Bool
    /// Asks for "Always", only when the first place reminder is made (owner, 2026-11-18).
    func requestAlwaysLocation() async
    /// How many of what was last handed over the iPhone isn't holding yet.
    func waitingReminders(planned: Int, places: Int) async -> Int
}

extension TaskReminderScheduling {
    public func waitingReminders(planned: Int, places: Int) async -> Int {
        max(0, planned - TaskReminderPlanner.budget) + max(0, places - TaskReminderPlanner.placeLimit)
    }
}
