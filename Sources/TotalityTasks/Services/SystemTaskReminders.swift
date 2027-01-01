import CoreLocation
import Foundation
import TotalityCore
import UserNotifications

/// Tasks' reminders on this iPhone: local notifications and Core Location region monitoring. There's no
/// push, so everything is set on the device and rings with no signal. Where the person is never leaves
/// the iPhone: iOS watches the regions, and Totality only hears "entered" or "left".
public final class SystemTaskReminders: NSObject, TaskReminderScheduling, @unchecked Sendable {
    public static let shared = SystemTaskReminders()

    private let manager: CLLocationManager
    private let lock = NSLock()
    private var authorizationWaiters: [CheckedContinuation<Void, Never>] = []
    private var started = false
    /// The words each watched place rings with. iOS may wake the app for a region with Tasks still sealed,
    /// so these are kept on the device, like a pending notification is, and never synced.
    private let placesFile: URL?

    override private init() {
        manager = CLLocationManager()
        placesFile = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("TaskPlaceReminders.json")
        super.init()
        manager.delegate = self
    }

    /// Call once at launch, so a notification action or a region event that wakes the app is handled.
    public func start() {
        let shouldStart = lock.withLock {
            guard !started else { return false }
            started = true
            return true
        }
        guard shouldStart else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let complete = UNNotificationAction(identifier: ReminderAction.completeID, title: "Complete", options: [])
        let snoozes = ReminderAction.Snooze.allCases.map { UNNotificationAction(identifier: $0.rawValue, title: $0.title, options: []) }
        center.setNotificationCategories([
            UNNotificationCategory(identifier: ReminderAction.category, actions: [complete] + snoozes, intentIdentifiers: [], options: []),
        ])
    }

    // MARK: - TaskReminderScheduling

    public func replace(with notifications: [PlannedTaskNotification], places: [PlannedPlace]) async {
        await replace(with: notifications, places: places, owner: nil)
    }

    public func replace(with notifications: [PlannedTaskNotification], places: [PlannedPlace], owner: String?) async {
        guard await Self.schedule(notifications, owner: owner) else { return }
        let center = UNUserNotificationCenter.current()
        // A finished or edited task's notification shouldn't stay on the lock screen.
        let live = Set(notifications.map(\.taskID))
        let delivered = await center.deliveredNotifications()
        center.removeDeliveredNotifications(withIdentifiers: delivered.map(\.request.identifier).filter {
            guard let id = TaskReminderPlanner.taskID(in: $0) else { return false }
            return !live.contains(id) && !places.contains { $0.taskID == id } && $0.hasPrefix(TaskReminderPlanner.prefix)
        })
        // Checked and set in one turn, so a refresh the last account started can't watch its places again.
        await MainActor.run {
            guard owner == nil || NotificationHub.shared.owner == owner else { return }
            watch(places, owner: owner)
        }
    }

    /// Replaces the alerts set for times. False when `owner` isn't the account here any more: a refresh can
    /// outlast a sign-out, and its account's tasks mustn't ring for the next one. No owner only clears.
    static func schedule(
        _ notifications: [PlannedTaskNotification], owner: String?,
        backend: any NotificationCenterBackend = DefaultNotificationCenterBackend.shared,
        hub hubProvider: @escaping @MainActor @Sendable () -> NotificationHub = { @MainActor in NotificationHub.shared }
    ) async -> Bool {
        let prefix = TaskReminderPlanner.prefix
        let revision = await MainActor.run { hubProvider().accountRevision }
        let pending = await backend.pendingRequests().map(\.identifier)
        let preferences: NotificationPreferences? = await MainActor.run {
            let hub = hubProvider()
            guard owner == nil || (hub.owner == owner && hub.accountRevision == revision) else { return nil }
            backend.removePending(identifiers: pending.filter { $0.hasPrefix(prefix) })
            return hub.preferences
        }
        guard let preferences else { return false }
        // None at all while the Notifications page has Tasks' reminders switched off (issue 232).
        guard let owner, preferences.isOn(NotificationHub.reminderKinds[0]) else {
            await MainActor.run { hubProvider().recordDeferredCount(prefix: prefix, count: 0) }
            return true
        }
        let available = PendingAlertBudget.available(replacing: prefix, pending: pending)
        let candidates = notifications.map {
            PlannedReminder(id: $0.id, fireDate: $0.fireDate, title: $0.title, body: $0.body, openItem: $0.taskID.uuidString)
        }
        let allocation = PendingAlertBudget.allocate(candidates, limit: min(available, TaskReminderPlanner.budget))
        let allowedIDs = Set(allocation.scheduled.map(\.id))
        let planned = notifications.filter { allowedIDs.contains($0.id) }
        PendingAlertBudget.clearEvicted(for: prefix)
        await MainActor.run { hubProvider().recordDeferredCount(prefix: prefix, count: allocation.deferredCount) }
        await PendingAlertBudget.makeRoom(for: planned.count, prefix: prefix, backend: backend)
        for item in planned {
            let alert = Self.request(
                id: item.id, taskID: item.taskID, title: item.title, body: item.body, at: item.fireDate, owner: owner,
                quiet: preferences.isQuiet(at: item.fireDate), session: revision
            )
            try? await backend.add(alert)
            let stillHere = await MainActor.run { hubProvider().owner == owner && hubProvider().accountRevision == revision }
            guard stillHere else {
                await backend.removeMatching(identifier: item.id, expectedOwner: owner, expectedSession: revision.uuidString)
                return false
            }
        }
        return true
    }

    public func waitingReminders(planned: Int, places: Int) async -> Int {
        let timed = await MainActor.run { NotificationHub.shared.deferredByPrefix[TaskReminderPlanner.prefix] ?? 0 }
        return timed + max(0, places - TaskReminderPlanner.placeLimit)
    }

    public func access() async -> ReminderAccess {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        let notifications: ReminderAccess.Notifications = switch settings.authorizationStatus {
        case .notDetermined: .notAsked
        case .denied: .denied
        default: .allowed
        }
        return ReminderAccess(notifications: notifications, location: locationAccess)
    }

    public func requestNotifications() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    public func requestAlwaysLocation() async {
        #if os(iOS)
        if manager.authorizationStatus == .authorizedWhenInUse {
            // iOS shows the step up to Always once at most, and may say nothing back, so don't wait.
            manager.requestAlwaysAuthorization()
            return
        }
        #endif
        guard manager.authorizationStatus == .notDetermined else { return }
        await withCheckedContinuation { continuation in
            lock.withLock { authorizationWaiters.append(continuation) }
            manager.requestAlwaysAuthorization()
        }
    }

    private var locationAccess: ReminderAccess.Location {
        switch manager.authorizationStatus {
        case .notDetermined: .notAsked
        case .authorizedAlways: .always
        #if os(iOS)
        case .authorizedWhenInUse: .whileUsing
        #endif
        default: .denied
        }
    }

    // MARK: - Places

    private func watch(_ places: [PlannedPlace], owner: String?) {
        saveWords(places, owner: owner)
        monitor(places)
        #if os(iOS)
        // More places than iOS will watch: hear about big moves, and watch the nearest ones again.
        if places.count > TaskReminderPlanner.placeLimit, CLLocationManager.significantLocationChangeMonitoringAvailable() {
            manager.startMonitoringSignificantLocationChanges()
        } else {
            manager.stopMonitoringSignificantLocationChanges()
        }
        #endif
    }

    private func monitor(_ places: [PlannedPlace]) {
        let here = manager.location?.coordinate
        let near = TaskReminderPlanner.nearest(places, latitude: here?.latitude, longitude: here?.longitude)
        let wanted = Dictionary(near.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for region in manager.monitoredRegions where region.identifier.hasPrefix(TaskReminderPlanner.prefix) {
            if let place = wanted[region.identifier], let circle = region as? CLCircularRegion, Self.matches(circle, place.place) { continue }
            manager.stopMonitoring(for: region)
        }
        guard CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self) else { return }
        let watched = Set(manager.monitoredRegions.map(\.identifier))
        for place in near where !watched.contains(place.id) {
            let region = CLCircularRegion(
                center: CLLocationCoordinate2D(latitude: place.place.latitude, longitude: place.place.longitude),
                radius: min(place.place.radius, manager.maximumRegionMonitoringDistance), identifier: place.id
            )
            region.notifyOnEntry = place.place.onArrival
            region.notifyOnExit = !place.place.onArrival
            manager.startMonitoring(for: region)
        }
    }

    /// Every saved place, so the nearest can be picked again after a move, the app closed or not.
    private func savedPlaces() -> [PlannedPlace] {
        guard let placesFile, let data = try? Data(contentsOf: placesFile),
              let words = try? JSONDecoder().decode([String: Words].self, from: data) else { return [] }
        return words.sorted { $0.key < $1.key }.compactMap { id, words in
            words.place.map { PlannedPlace(id: id, taskID: words.taskID, place: $0, title: words.title, body: words.body) }
        }
    }

    private static func matches(_ region: CLCircularRegion, _ place: ReminderPlace) -> Bool {
        abs(region.center.latitude - place.latitude) < 1e-6 && abs(region.center.longitude - place.longitude) < 1e-6
            && abs(region.radius - place.radius) < 1 && region.notifyOnEntry == place.onArrival
    }

    private struct Words: Codable {
        let taskID: UUID
        let title: String
        let body: String
        let owner: String?
        var place: ReminderPlace?
    }

    private func saveWords(_ places: [PlannedPlace], owner: String?) {
        guard let placesFile else { return }
        let words = Dictionary(places.map { ($0.id, Words(taskID: $0.taskID, title: $0.title, body: $0.body, owner: owner, place: $0.place)) }, uniquingKeysWith: { a, _ in a })
        if words.isEmpty {
            try? FileManager.default.removeItem(at: placesFile)
            return
        }
        try? FileManager.default.createDirectory(at: placesFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        try? JSONEncoder().encode(words).write(to: placesFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try? JSONEncoder().encode(words).write(to: placesFile, options: .atomic)
        #endif
    }

    private func words(for identifier: String) -> Words? {
        guard let placesFile, let data = try? Data(contentsOf: placesFile) else { return nil }
        return (try? JSONDecoder().decode([String: Words].self, from: data))?[identifier]
    }

    private func ring(_ region: CLRegion) {
        guard region.identifier.hasPrefix(TaskReminderPlanner.prefix), let words = words(for: region.identifier) else { return }
        Task { @MainActor in
            let hub = NotificationHub.shared
            // iOS may wake the app for this before anyone's account is known.
            guard hub.allows(NotificationHub.reminderKinds[0]), hub.owner == nil || hub.owner == words.owner else { return }
            try? await UNUserNotificationCenter.current().add(Self.request(
                id: TaskReminderPlanner.notificationID(words.taskID, Date()), taskID: words.taskID,
                title: words.title, body: words.body, at: nil, owner: words.owner, quiet: hub.preferences.isQuiet(at: Date())
            ))
        }
    }

    // MARK: - Notifications

    static func request(
        id: String, taskID: UUID, title: String, body: String, at date: Date?, owner: String? = nil,
        quiet: Bool = false, session: UUID? = nil
    ) -> UNNotificationRequest {
        AlertRequest.make(
            id: id, title: title, from: NotificationWording.subtitle(for: .tasks), body: body, thread: "tasks",
            target: NotificationTarget(module: .tasks, kind: "task", item: taskID.uuidString, owner: owner),
            category: ReminderAction.category, at: date, quiet: quiet, session: session, extra: ["task": taskID.uuidString]
        )
    }

    static func target(from userInfo: [AnyHashable: Any]) -> NotificationTarget? {
        guard let raw = userInfo["task"] as? String, let id = UUID(uuidString: raw) else { return nil }
        return NotificationTarget(module: .tasks, kind: "task", item: id.uuidString, owner: userInfo["totality.owner"] as? String)
    }

    /// Adjusts the system schedule after the tap is saved, even while the Tasks vault is sealed.
    @MainActor
    private static func updatePending(for action: ReminderAction, target: NotificationTarget, owner: String, title: String, body: String) async {
        let center = UNUserNotificationCenter.current()
        let prefix = TaskReminderPlanner.prefix + action.taskID.uuidString.lowercased() + "."
        let pending = await center.pendingNotificationRequests().filter {
            $0.identifier.hasPrefix(prefix) && Self.target(from: $0.content.userInfo)?.owner == target.owner
        }
        guard NotificationHub.shared.ownerForLocalAction(target) == owner,
              let queued = try? ReminderActionQueue.shared.pending(for: owner),
              queued.last(where: { $0.taskID == action.taskID }) == action else { return }
        center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier))
        if case .snooze(let until) = action.kind, until > Date() {
            try? await center.add(Self.request(
                id: TaskReminderPlanner.notificationID(action.taskID, until), taskID: action.taskID,
                title: title, body: body, at: until, owner: owner,
                quiet: NotificationHub.shared.preferences.isQuiet(at: until)
            ))
        }
    }

    /// Lets the open Tasks model know an action is waiting in its queue.
    @MainActor public var onAction: (@Sendable @MainActor () async -> Void)?
}

extension SystemTaskReminders: UNUserNotificationCenterDelegate {
    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping @Sendable (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping @Sendable () -> Void
    ) {
        let tappedAt = Date()
        let request = response.notification.request
        let info = request.content
        guard info.categoryIdentifier == ReminderAction.category, let target = Self.target(from: info.userInfo) else {
            completionHandler()
            return
        }
        let responseID = response.actionIdentifier
        #if os(iOS)
        if responseID == UNNotificationDefaultActionIdentifier {
            Task { @MainActor in
                await NotificationHub.shared.respond(to: target, action: nil, text: nil)
                completionHandler()
            }
            return
        }
        #endif
        guard let taskID = UUID(uuidString: target.item),
              let action = ReminderAction(taskID: taskID, response: responseID, at: tappedAt, calendar: .autoupdatingCurrent) else {
            completionHandler()
            return
        }
        let identifier = request.identifier
        let title = info.title
        let body = info.body
        Task { @MainActor in
            defer { completionHandler() }
            guard let owner = NotificationHub.shared.ownerForLocalAction(target) else { return }
            do {
                try ReminderActionQueue.shared.add(action, owner: owner)
            } catch {
                return
            }
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [identifier])
            await Self.updatePending(for: action, target: target, owner: owner, title: title, body: body)
            await onAction?()
        }
    }
}

extension SystemTaskReminders: CLLocationManagerDelegate {
    public func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard manager.authorizationStatus != .notDetermined else { return }
        let waiters = lock.withLock {
            defer { authorizationWaiters.removeAll() }
            return authorizationWaiters
        }
        waiters.forEach { $0.resume() }
    }

    public func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let places = savedPlaces()
        if places.count > TaskReminderPlanner.placeLimit { monitor(places) }
    }

    public func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {}

    public func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
        ring(region)
    }

    public func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
        ring(region)
    }
}
