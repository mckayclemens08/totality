import CryptoKit
import Foundation
import Observation
import UserNotifications

/// Where alerts are posted. iOS in the app, a list in tests.
@MainActor
public protocol AlertPoster: AnyObject {
    func post(_ alert: PlannedAlert) async
    func setBadge(_ count: Int) async
}

/// The one notifications system (issue 232). Each module's adapter plugs in as a `NotificationSource`.
/// When a silent push or a refresh wakes the app, the hub asks every source what's new, applies the
/// Notifications page's choices, and posts the alerts itself. The words are written here, on the phone:
/// the push that woke it said nothing at all.
///
/// It is also the one delegate iOS tells about taps and lock-screen buttons. Anything that isn't its own
/// (Tasks' reminders, which came first) goes on to `fallback` unchanged.
@MainActor
@Observable
public final class NotificationHub: NSObject {
    public static let shared = NotificationHub()

    /// Alerts for kinds no source registers, because their module schedules them itself on the device:
    /// Tasks' and Calendar's reminders. They still get a switch.
    public nonisolated static let reminderKinds = [
        NotificationKind(module: .tasks, key: "reminder", name: "Reminders", detail: ""),
        NotificationKind(module: .calendar, key: "reminder", name: "Event alerts", detail: ""),
        NotificationKind(module: .clock, key: "alarm", name: "Alarms", detail: "Ring through quiet hours. Off means alarms you set won't ring"),
        NotificationKind(module: .clock, key: "timer", name: "Timers", detail: "Ring through quiet hours"),
        NotificationKind(module: .weather, key: "warning", name: "Severe weather warnings", detail: "Ring through quiet hours"),
        NotificationKind(module: .weather, key: "advisory", name: "Advisories and watches", detail: "Wait until quiet hours end", startsOn: false),
        NotificationKind(module: .health, key: "calories", name: "Calorie goal", detail: "At 8 pm, only if you're short"),
        NotificationKind(module: .health, key: "protein", name: "Protein goal", detail: "At 8 pm, only if you're short"),
        NotificationKind(module: .health, key: "steps", name: "Steps goal", detail: "At 8 pm, only if you're short"),
        NotificationKind(module: .health, key: "workout", name: "Workout reminder", detail: "At 6 pm, if you haven't trained today", startsOn: false),
    ]
    /// Health's evening reminders, which Health plans on the device.
    public static var healthGoalKinds: [NotificationKind] { Array(reminderKinds[6...9]) }
    public static var clockAlarms: NotificationKind { reminderKinds[2] }
    public static var clockTimers: NotificationKind { reminderKinds[3] }
    public static var weatherWarnings: NotificationKind { reminderKinds[4] }
    public static var weatherAdvisories: NotificationKind { reminderKinds[5] }

    public private(set) var sources: [ModuleID: any NotificationSource] = [:]
    /// The Notifications page's choices, read from and saved to this device.
    public var preferences: NotificationPreferences {
        didSet {
            guard preferences != oldValue else { return }
            store.current = preferences
            for watcher in preferencesChanged.values { watcher() }
        }
    }
    /// A pending alert tap retained until the destination acknowledges it or confirms it unavailable (HOME-18).
    public struct OpenRequest: Equatable, Identifiable, Sendable {
        public enum Status: Equatable, Sendable {
            case pending
            case arriving
            case unavailable(String)
        }

        public let id: UUID
        public let target: NotificationTarget
        public var status: Status

        public init(id: UUID = UUID(), target: NotificationTarget, status: Status = .pending) {
            self.id = id
            self.target = target
            self.status = status
        }
    }

    /// Queued taps waiting for account activation, registration, sync, and visible acknowledgment.
    public private(set) var pendingOpens: [OpenRequest] = []
    /// The most recent tap waits here until its account and its module's adapter are ready.
    public private(set) var requestedTarget: NotificationTarget?
    /// Plain notice for the last alert that was confirmed unavailable (deleted, expired, or lost access).
    public var unavailableNotice: String?
    /// Set when the person taps a monitoring alert, so the app opens Activity directly (cause 13).
    public var requestedActivity = false
    /// Deferred reminder counts per scheduler prefix when iOS's 64-alert limit is full (NOTE-08).
    public private(set) var deferredByPrefix: [String: Int] = [:]
    public var deferredAlertsCount: Int { deferredByPrefix.values.reduce(0, +) }
    public private(set) var routingRevision = UUID()
    public private(set) var owner: String?
    /// Whether Totality is on screen. Then the modules are already showing what's new, so nothing is posted.
    @ObservationIgnored public var isInFront: @MainActor () -> Bool = { false }
    /// Modules that schedule their own alerts, such as Clock, re-plan when a switch changes.
    @ObservationIgnored public var preferencesChanged: [String: @MainActor () -> Void] = [:]
    /// The in-app list behind the bell and the heart. It gets every alert the switches allow, rung or not.
    @ObservationIgnored public var activity: ActivityLog = .shared
    @ObservationIgnored public nonisolated(unsafe) var fallback: (any UNUserNotificationCenterDelegate)?

    /// Alerts the notification extension already showed when their push arrived (Messages, once this
    /// phone asked the push service for visible alerts). The hub only marks them seen.
    @ObservationIgnored public var shownByPush: @MainActor (AppNotification) -> Bool = {
        guard $0.kind.module == .messages else { return false }
        return $0.kind.key == "request" ? PushShownAlerts.shared.covers(room: $0.thread)
            : PushShownAlerts.shared.covers(room: $0.thread, date: $0.date)
    }
    /// The longest a round waits for the slowest module. iOS gives a push about 30 seconds.
    @ObservationIgnored public var roundLimit: Duration = .seconds(25)
    @ObservationIgnored private let store: NotificationSettingsStore
    @ObservationIgnored private let seen: SeenAlerts
    @ObservationIgnored private var poster: (any AlertPoster)?
    @ObservationIgnored private var collecting: Task<Int, Never>?
    @ObservationIgnored private var pendingActions: [(NotificationTarget, NotificationAction, String?)] = []
    @ObservationIgnored public private(set) var accountRevision = UUID()
    @ObservationIgnored private var acceptsLegacyResponses = true
    @ObservationIgnored private var pendingCalendarSnoozes: [(NotificationTarget, NotificationCenterBox)] = []
    @ObservationIgnored private var started = false
    @ObservationIgnored private let clock: @Sendable () -> Date
    @ObservationIgnored private let clearDelivered: @MainActor () -> Void

    public init(
        store: NotificationSettingsStore = .shared, seen: SeenAlerts = SeenAlerts(), poster: (any AlertPoster)? = nil,
        clock: @escaping @Sendable () -> Date = Date.init,
        clearDelivered: @escaping @MainActor () -> Void = { UNUserNotificationCenter.current().removeAllDeliveredNotifications() }
    ) {
        self.store = store
        self.seen = seen
        self.poster = poster
        self.clock = clock
        self.clearDelivered = clearDelivered
        preferences = store.current
        super.init()
    }

    /// Every kind with a switch, in the order the page lists modules.
    public var kinds: [NotificationKind] {
        let order: [ModuleID] = [.social, .messages, .mail, .tasks, .calendar, .health, .clock, .weather]
        let all = sources.values.flatMap(\.kinds) + Self.reminderKinds
        return all.sorted { (order.firstIndex(of: $0.module) ?? 99, $0.module.rawValue) < (order.firstIndex(of: $1.module) ?? 99, $1.module.rawValue) }
    }

    /// Binds a cold-start response only after the signed-in account is known.
    public func activate(owner: String) {
        guard self.owner != owner else { return }
        if self.owner != nil { resetAccount() }
        self.owner = owner
        activity.activate(owner: owner)
        pendingOpens = pendingOpens.filter { accepts($0.target) }
        if let target = requestedTarget, !accepts(target) { requestedTarget = pendingOpens.first?.target }
        else if requestedTarget == nil { requestedTarget = pendingOpens.first?.target }
        pendingActions = pendingActions.filter { accepts($0.0) }
        routingRevision = UUID()
        for module in Array(sources.keys) { deliverActions(for: module) }
        let snoozes = pendingCalendarSnoozes
        pendingCalendarSnoozes.removeAll()
        let revision = accountRevision
        guard !snoozes.isEmpty else { return }
        Task {
            for (target, box) in snoozes {
                guard revision == accountRevision else { return }
                await snoozeCalendar(target, box: box)
            }
        }
    }

    public func resetAccount(clearDeliveredAlerts: Bool = true, keepPendingForOwner: String? = nil) {
        if clearDeliveredAlerts { clearDelivered() }
        collecting?.cancel()
        collecting = nil
        owner = nil
        activity.reset()
        // The notification extension stops opening the old account's messages at once, and the share
        // sheet stops listing its channels.
        SharedContainer.account = nil
        PushShownAlerts.shared.clear()
        ShareHandoff.shared?.clearDirectory()
        if let keepPendingForOwner {
            pendingOpens = pendingOpens.filter { $0.target.owner == keepPendingForOwner }
            requestedTarget = pendingOpens.first?.target
        } else {
            pendingOpens.removeAll()
            requestedTarget = nil
        }
        pendingActions.removeAll()
        pendingCalendarSnoozes.removeAll()
        sources.removeAll()
        accountRevision = UUID()
        acceptsLegacyResponses = false
        routingRevision = UUID()
    }

    public func register(_ source: any NotificationSource) {
        sources[source.module] = source
        routingRevision = UUID()
        deliverActions(for: source.module)
    }

    public func unregister(_ module: ModuleID) {
        sources[module] = nil
    }

    private func accepts(_ target: NotificationTarget) -> Bool {
        guard let owner else { return false }
        if let targetOwner = target.owner { return targetOwner == owner }
        return acceptsLegacyResponses
    }

    /// A device-scheduled action can be saved before its account opens if the alert names its owner.
    public func ownerForLocalAction(_ target: NotificationTarget) -> String? {
        if let owner { return accepts(target) ? owner : nil }
        return acceptsLegacyResponses ? target.owner : nil
    }

    /// Enqueues an open request for the current or future matching account, deduplicating redeliveries.
    @discardableResult
    public func enqueueOpen(_ target: NotificationTarget) -> UUID {
        if let existing = pendingOpens.first(where: { $0.target == target }) {
            requestedTarget = pendingOpens.first?.target
            return existing.id
        }
        let request = OpenRequest(target: target)
        pendingOpens.append(request)
        requestedTarget = pendingOpens.first?.target
        routingRevision = UUID()
        return request.id
    }

    public func recordDeferredCount(prefix: String, count: Int) {
        if count > 0 { deferredByPrefix[prefix] = count }
        else { deferredByPrefix.removeValue(forKey: prefix) }
    }

    /// Returns the queue head when it belongs to the active account and its source is registered (HOME-18).
    /// Never bypasses the queue head so taps always open strictly in order.
    public func peekOpenRequest() -> OpenRequest? {
        guard let head = pendingOpens.first, accepts(head.target), sources[head.target.module] != nil else { return nil }
        return head
    }

    /// Drops an open request because the person explicitly closed "Still arriving".
    public func dismissOpen(_ id: UUID) {
        pendingOpens.removeAll { $0.id == id }
        requestedTarget = pendingOpens.first?.target
        routingRevision = UUID()
    }

    /// Marks an open request as waiting on sync ("Still arriving") so the UI can show progress and retry.
    /// Idempotent so already-arriving requests never re-trigger routing loops.
    public func markArriving(_ id: UUID) {
        guard let index = pendingOpens.firstIndex(where: { $0.id == id }) else { return }
        guard pendingOpens[index].status != .arriving else { return }
        pendingOpens[index].status = .arriving
        routingRevision = UUID()
    }

    /// The queue head when it is actively waiting to open ("Still arriving").
    public var activeArrivingRequest: OpenRequest? {
        guard let head = pendingOpens.first, head.status == .arriving else { return nil }
        return head
    }

    /// Confirms the exact destination is visibly open and removes the request.
    public func acknowledgeOpen(_ id: UUID) {
        pendingOpens.removeAll { $0.id == id }
        requestedTarget = pendingOpens.first?.target
        routingRevision = UUID()
    }

    /// Ends the wait when the item is confirmed deleted, expired, or no longer accessible.
    public func failOpen(_ id: UUID, reason: String) {
        pendingOpens.removeAll { $0.id == id }
        requestedTarget = pendingOpens.first?.target
        unavailableNotice = reason
        routingRevision = UUID()
    }

    /// Peeks the next eligible open request, prepares the destination, and marks it `.arriving`
    /// WITHOUT removing it from the queue. Only `acknowledgeOpen(_:)` or `failOpen(_:reason:)` removes it (HOME-18).
    public func prepareNextOpen() -> OpenRequest? {
        guard let request = peekOpenRequest(), let source = sources[request.target.module] else { return nil }
        if request.status == .pending, let index = pendingOpens.firstIndex(where: { $0.id == request.id }) {
            pendingOpens[index].status = .arriving
        }
        source.prepareToOpen(request.target)
        return pendingOpens.first { $0.id == request.id } ?? request
    }

    /// Prepares the exact item and consumes the request in the same main-actor turn.
    /// Advances `routingRevision` so any queued follow-up tap is never stranded.
    public func takeOpenRequest() -> ModuleID? {
        guard let target = requestedTarget, accepts(target), let source = sources[target.module] else { return nil }
        pendingOpens.removeAll { $0.target == target }
        requestedTarget = pendingOpens.first?.target
        routingRevision = UUID()
        source.prepareToOpen(target)
        return target.module
    }

    public func discardOpenRequest() {
        pendingOpens.removeAll()
        requestedTarget = nil
        requestedActivity = false
        deferredByPrefix.removeAll()
    }

    private func deliverActions(for module: ModuleID) {
        guard let source = sources[module], owner != nil else { return }
        let queued = pendingActions.filter { $0.0.module == module && accepts($0.0) }
        pendingActions.removeAll { $0.0.module == module }
        guard !queued.isEmpty else { return }
        let revision = accountRevision
        Task {
            for (target, action, text) in queued {
                guard accountRevision == revision, sources[module] === source else { return }
                await source.perform(action, on: target, text: text)
            }
            await updateBadge()
        }
    }

    /// Whether this kind may ring, for modules that schedule their own reminders.
    public func allows(_ kind: NotificationKind) -> Bool { preferences.isOn(kind) }

    /// Asks every source what's new and posts it. Asking while a round is running waits for that one.
    /// Returns how many alerts were posted.
    @discardableResult
    public func collect() async -> Int {
        if let collecting { return await collecting.value }
        let revision = accountRevision
        let task = Task { @MainActor in
            guard revision == self.accountRevision else { return 0 }
            return await self.round()
        }
        collecting = task
        let posted = await task.value
        if revision == accountRevision { collecting = nil }
        return posted
    }

    private func round() async -> Int {
        let poster = poster ?? SystemAlertPoster.shared
        var posted = 0
        let revision = accountRevision
        guard let owner else { return 0 }
        // Every module fetches at once, and each posts as soon as it's ready, so a slow one (a Matrix
        // sync, say) doesn't use up a background wake's time before the others are even asked.
        let modules = sources.keys.sorted { $0.rawValue < $1.rawValue }
        let (results, finish) = AsyncStream.makeStream(of: (ModuleID, ObjectIdentifier, [AppNotification]).self)
        for module in modules {
            guard let source = sources[module] else { continue }
            let sourceID = ObjectIdentifier(source)
            Task { @MainActor in
                guard revision == self.accountRevision, self.sources[module] === source else {
                    finish.yield((module, sourceID, []))
                    return
                }
                let notes = await source.newNotifications()
                guard self.sources[module] === source else {
                    finish.yield((module, sourceID, []))
                    return
                }
                // The module has moved past what it found, so an answer after the round closed is posted
                // here or never.
                if case .terminated = finish.yield((module, sourceID, notes)), !notes.isEmpty, revision == self.accountRevision {
                    _ = await self.post(notes, module: module, sourceID: sourceID, revision: revision, owner: owner, poster: poster)
                    await self.updateBadge(poster)
                }
            }
        }
        var heard = 0
        if modules.isEmpty { finish.finish() }
        // A module that never answers (a Matrix sync that stalls) mustn't hold the round, or every later
        // round, which waits on this one. What it finds after this goes out when it answers.
        let limit = roundLimit
        let timer = Task { @MainActor in
            try? await Task.sleep(for: limit)
            finish.finish()
        }
        defer { timer.cancel() }
        for await (module, sourceID, notes) in results {
            heard += 1
            if accountRevision == revision,
               let active = sources[module],
               ObjectIdentifier(active) == sourceID,
               !notes.isEmpty {
                posted += await post(notes, module: module, sourceID: sourceID, revision: revision, owner: owner, poster: poster)
            }
            if heard == modules.count { break }
        }
        finish.finish()
        guard accountRevision == revision else { return posted }
        await updateBadge(poster)
        return posted
    }

    /// Posts what one module found, or in front only marks it seen, so it isn't alerted later.
    private func post(_ notes: [AppNotification], module: ModuleID, sourceID: ObjectIdentifier, revision: UUID, owner: String, poster: any AlertPoster) async -> Int {
        func sourceMatches() -> Bool {
            guard accountRevision == revision, let active = sources[module] else { return false }
            return ObjectIdentifier(active) == sourceID
        }
        func seenID(_ id: String) -> String {
            let input = "\(owner.utf8.count):\(owner)\(id)"
            return Data(SHA256.hash(data: Data(input.utf8))).base64EncodedString()
        }
        var posted = 0
        if sourceMatches() {
            activity.record(notes.filter { preferences.isOn($0.kind) }, owner: owner, keepsPrivateText: preferences.showsPrivateText)
        }
        do {
            // Fetched even in front, so what's seen there isn't alerted later.
            guard !isInFront() else {
                seen.add(notes.map { seenID($0.id) })
                return 0
            }
            for note in notes.sorted(by: { $0.date < $1.date }) where !seen.contains(seenID(note.id)) {
                guard sourceMatches() else { return posted }
                seen.add([seenID(note.id)])
                if shownByPush(note) { continue }
                guard sourceMatches() else { return posted }
                guard let alert = PlannedAlert.plan(note, preferences: preferences, now: clock(), owner: owner) else { continue }
                await poster.post(alert)
                posted += 1
            }
        }
        return posted
    }

    /// Brings everything new into the in-app list: what modules fetched, and reminders this phone
    /// scheduled itself that have gone off (Tasks, Calendar, Health). Nothing rings while doing it.
    public func refreshActivity() async {
        await collect()
        guard owner != nil else { return }
        let revision = accountRevision
        let delivered = await UNUserNotificationCenter.current().deliveredNotifications()
        guard revision == accountRevision else { return }
        for note in delivered where !note.request.identifier.hasPrefix("totality.") {
            let content = note.request.content
            guard let target = NotificationTarget(userInfo: content.userInfo), accepts(target),
                  preferences.isOn(target.module) else { continue }
            activity.recordDelivered(
                id: "delivered." + note.request.identifier, title: content.title, body: content.body,
                target: target, kind: target.kind, date: note.date
            )
        }
    }

    /// The icon's badge: what each module with badges on says is waiting.
    public func updateBadge(_ poster: (any AlertPoster)? = nil) async {
        let count = sources.values.filter { preferences.badges($0.module) }.reduce(0) { $0 + max(0, $1.badgeCount()) }
        await (poster ?? self.poster ?? SystemAlertPoster.shared).setBadge(count)
    }

    /// A tap or a button on one of the hub's alerts.
    public func respond(to target: NotificationTarget, action: NotificationAction?, text: String?) async {
        guard target.owner != nil || acceptsLegacyResponses, owner == nil || accepts(target) else { return }
        if let action {
            // Older Tasks reminders still resolve against the current account's exact task.
            guard target.owner != nil || target.module == .tasks else { return }
            if owner != nil, let source = sources[target.module] {
                await source.perform(action, on: target, text: text)
                await updateBadge()
            } else {
                pendingActions.append((target, action, text))
            }
        } else {
            enqueueOpen(target)
        }
    }

    private func snoozeCalendar(_ target: NotificationTarget, box: NotificationCenterBox) async {
        // Calendar's alerts and Remind me's, which point at the item's own module.
        // The thread survives each snooze's re-post, so a Remind me alert can be snoozed again and again.
        let remindMe = box.request.content.threadIdentifier == RemindMe.thread
        guard target.module == .calendar || remindMe, target.owner != nil || acceptsLegacyResponses else { return }
        if owner == nil {
            pendingCalendarSnoozes.append((target, box))
            return
        }
        guard accepts(target) else { return }
        let again = Self.snoozed(box.request, minutes: AlertOffset.snoozeMinutes)
        try? await box.center.add(again)
        box.center.removeDeliveredNotifications(withIdentifiers: [box.request.identifier])
    }

    // MARK: iOS

    /// Call once at launch, after anything else that sets notification categories, so a tap that opened
    /// the app is handled.
    public func start() {
        let center = UNUserNotificationCenter.current()
        if fallback == nil, let current = center.delegate, !(current is NotificationHub) { fallback = current }
        center.delegate = self
        guard !started else { return }
        started = true
        Task {
            let existing = await center.notificationCategories()
            let ours = Set(PlannedAlert.categories.map(Self.category))
            let kept = existing.filter { !$0.identifier.hasPrefix("totality.") }
            center.setNotificationCategories(kept.union(ours))
        }
    }

    /// Asks iOS for permission the first time. It does nothing once the person has answered.
    public func askPermission() async {
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().authorizationStatus == .notDetermined else { return }
        _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
    }

    nonisolated static func category(_ actions: [NotificationAction]) -> UNNotificationCategory {
        let buttons: [UNNotificationAction] = actions.map { action in
            var options: UNNotificationActionOptions = action.needsUnlock ? [.authenticationRequired] : []
            if action == .open { options.insert(.foreground) }
            if action == .reply {
                return UNTextInputNotificationAction(
                    identifier: action.identifier, title: action.title, options: options,
                    textInputButtonTitle: "Send", textInputPlaceholder: "Message"
                )
            }
            return UNNotificationAction(identifier: action.identifier, title: action.title, options: options)
        }
        return UNNotificationCategory(identifier: PlannedAlert.category(for: actions), actions: buttons, intentIdentifiers: [], options: [])
    }
}

private final class NotificationCenterBox: @unchecked Sendable {
    let center: UNUserNotificationCenter
    let request: UNNotificationRequest
    init(_ center: UNUserNotificationCenter, _ request: UNNotificationRequest) {
        self.center = center
        self.request = request
    }
}

private struct NotificationResponseBox: @unchecked Sendable {
    let center: UNUserNotificationCenter
    let response: UNNotificationResponse
}

extension NotificationHub: UNUserNotificationCenterDelegate {
    nonisolated public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping @Sendable (UNNotificationPresentationOptions) -> Void
    ) {
        // Tasks' reminders, the only others, show the same way.
        completionHandler([.banner, .list, .sound])
    }

    nonisolated public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping @Sendable () -> Void
    ) {
        let content = response.notification.request.content
        // Monitoring alerts carry no incident ID and open Activity directly (cause 13).
        if (content.userInfo["totality.open"] as? String) == "activity" {
            Task { @MainActor in
                self.requestedActivity = true
                self.routingRevision = UUID()
                completionHandler()
            }
            return
        }
        // Ask's reminders carry a target and no category, so they're the hub's too. Tasks' have their own.
        let reg = PushRegistration.current()
        let decodedTarget = Self.handles(content.categoryIdentifier)
            ? (NotificationTarget(userInfo: content.userInfo)
               ?? NotificationTarget.fromRawPush(
                userInfo: content.userInfo,
                owner: SharedContainer.account,
                registration: reg?.account == SharedContainer.account ? reg?.id : nil
               ))
            : nil
        guard let target = decodedTarget else {
            let forwarded = NotificationResponseBox(center: center, response: response)
            Task { @MainActor in
                let selector = #selector(UNUserNotificationCenterDelegate.userNotificationCenter(_:didReceive:withCompletionHandler:))
                if let fallback, fallback.responds(to: selector) {
                    fallback.userNotificationCenter?(forwarded.center, didReceive: forwarded.response,
                                                     withCompletionHandler: completionHandler)
                } else {
                    completionHandler()
                }
            }
            return
        }
        let identifier = response.notification.request.identifier
        var action = NotificationAction(identifier: response.actionIdentifier)
        if action == .snoozeTen {
            // Done right here: the words are already in the alert, so it works with Calendar still sealed.
            let box = NotificationCenterBox(center, response.notification.request)
            Task { @MainActor in
                await self.snoozeCalendar(target, box: box)
                completionHandler()
            }
            return
        }
        // The Open button is a tap that was asked for by name.
        guard action != nil || response.actionIdentifier == UNNotificationDefaultActionIdentifier else {
            completionHandler()
            return
        }
        if action == .open { action = nil }
        let resolvedAction = action
        let text = (response as? UNTextInputNotificationResponse)?.userText
        Task { @MainActor in
            if resolvedAction != nil { await AppRefresh.shared.beginBackgroundWork() }
            await self.respond(to: target, action: resolvedAction, text: text)
            // A button finished the job, so the alert leaves the lock screen.
            if resolvedAction != nil {
                UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [identifier])
                // A reply from the lock screen started the message sync, which has to stop before iOS
                // suspends the app again.
                await AppRefresh.shared.endBackgroundWork()
            }
            completionHandler()
        }
    }
}

extension NotificationHub {
    nonisolated static let snoozePrefix = "totality.snooze."

    /// Whether a tap on an alert with this category is the hub's to answer.
    nonisolated static func handles(_ category: String) -> Bool {
        category.isEmpty || category.hasPrefix("totality.")
    }

    /// The same alert again after `minutes`. Its identifier is its own, so a Calendar refresh that replaces
    /// the planned alerts can't remove it.
    nonisolated static func snoozed(_ request: UNNotificationRequest, minutes: Int) -> UNNotificationRequest {
        let content = (request.content.mutableCopy() as? UNMutableNotificationContent) ?? UNMutableNotificationContent()
        return UNNotificationRequest(
            identifier: snoozePrefix + UUID().uuidString.lowercased(), content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: Double(max(1, minutes)) * 60, repeats: false)
        )
    }

    /// Hands an alert that isn't the hub's to the delegate that was there before, through the call iOS
    /// itself would have made.
    nonisolated func forward(_ center: UNUserNotificationCenter, _ response: UNNotificationResponse) {
        fallback?.userNotificationCenter?(center, didReceive: response, withCompletionHandler: {})
    }
}

/// Posts to iOS.
@MainActor
public final class SystemAlertPoster: AlertPoster {
    public static let shared = SystemAlertPoster()

    public func post(_ alert: PlannedAlert) async {
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.subtitle = alert.subtitle
        content.body = alert.body
        content.threadIdentifier = alert.thread
        content.categoryIdentifier = alert.category
        content.userInfo = alert.userInfo
        if alert.isQuiet {
            content.interruptionLevel = .passive
        } else {
            content.sound = .default
        }
        let request = UNNotificationRequest(identifier: alert.identifier, content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }

    public func setBadge(_ count: Int) async {
        try? await UNUserNotificationCenter.current().setBadgeCount(count)
    }
}

/// The alerts already posted, so the same event never rings twice. IDs only, the newest few hundred.
public final class SeenAlerts: @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String
    private let most: Int
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard, key: String = "notifications.seen", most: Int = 500) {
        self.defaults = defaults
        self.key = key
        self.most = most
    }

    public func contains(_ id: String) -> Bool {
        lock.withLock { (defaults.stringArray(forKey: key) ?? []).contains(id) }
    }

    public func add(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        lock.withLock {
            var all = defaults.stringArray(forKey: key) ?? []
            for id in ids where !all.contains(id) { all.append(id) }
            defaults.set(Array(all.suffix(most)), forKey: key)
        }
    }
}
