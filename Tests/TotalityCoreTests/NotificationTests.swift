import Foundation
import Testing
import UserNotifications
@testable import TotalityCore

private let like = NotificationKind(module: .social, key: "like", name: "Likes", detail: "")
private let noisy = NotificationKind(module: .social, key: "friendsPost", name: "Friends posts", detail: "", startsOn: false)

private func note(_ id: String, kind: NotificationKind = like, isPrivate: Bool = false, closeFriend: Bool = false) -> AppNotification {
    AppNotification(
        id: id, kind: kind, title: "@jonah_r liked your post", body: "First frost", isPrivate: isPrivate, thread: "p1",
        target: NotificationTarget(module: .social, kind: "post", item: "p1"), fromCloseFriend: closeFriend, date: Date()
    )
}

private func at(_ hour: Int, _ minute: Int = 0) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: hour, minute: minute))!
}

private var utc: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}

struct NotificationPreferencesTests {
    @Test func kindsStartWhereTheySayAndFlip() {
        var prefs = NotificationPreferences()
        #expect(prefs.isOn(like) && !prefs.isOn(noisy))
        prefs.set(like, on: false)
        prefs.set(noisy, on: true)
        #expect(!prefs.isOn(like) && prefs.isOn(noisy))
        prefs.set(.social, on: false)
        #expect(!prefs.isOn(noisy))
    }

    @Test func quietHoursRunPastMidnight() {
        var prefs = NotificationPreferences()
        prefs.quietHoursOn = true
        #expect(prefs.isQuiet(at: at(23), in: utc) && prefs.isQuiet(at: at(6, 59), in: utc))
        #expect(!prefs.isQuiet(at: at(7), in: utc) && !prefs.isQuiet(at: at(12), in: utc))
        prefs.quietStart = 13 * 60
        prefs.quietEnd = 14 * 60
        #expect(prefs.isQuiet(at: at(13, 30), in: utc) && !prefs.isQuiet(at: at(23), in: utc))
    }

    @Test func planAppliesQuietGroupingAndPreviews() throws {
        var prefs = NotificationPreferences()
        prefs.quietHoursOn = true
        prefs.showsPrivateText = false
        let quiet = try #require(PlannedAlert.plan(note("a", isPrivate: true), preferences: prefs, now: at(23), calendar: utc))
        #expect(quiet.isQuiet && quiet.body.isEmpty && quiet.thread == "social.p1")
        #expect(quiet.userInfo["totality.item"] == "p1" && quiet.category == "totality.open")
        prefs.closeFriendsBreakThrough = true
        let loud = try #require(PlannedAlert.plan(note("b", closeFriend: true), preferences: prefs, now: at(23), calendar: utc))
        #expect(!loud.isQuiet && loud.body == "First frost" && loud.thread == "social.p1")
        prefs.set(like, on: false)
        #expect(PlannedAlert.plan(note("c"), preferences: prefs, now: at(12), calendar: utc) == nil)
    }

    @Test func targetsAndActionsRoundTrip() {
        let target = NotificationTarget(module: .messages, kind: "chat", item: "!room:usetotality.com")
        #expect(NotificationTarget(userInfo: target.userInfo) == target)
        for action in NotificationAction.allCases { #expect(NotificationAction(identifier: action.identifier) == action) }
        #expect(PlannedAlert.category(for: [.reply, .markRead]) == "totality.reply+markRead")
    }
}

@MainActor
private final class FakePoster: AlertPoster {
    var posted: [PlannedAlert] = []
    var badge = -1
    func post(_ alert: PlannedAlert) async { posted.append(alert) }
    func setBadge(_ count: Int) async { badge = count }
}

@MainActor
private final class FakeSource: NotificationSource {
    let module: ModuleID
    let kinds = [like, noisy]
    var next: [AppNotification] = []
    var opened: NotificationTarget?
    var performed: [(NotificationAction, String?)] = []
    init(module: ModuleID = .social) { self.module = module }
    func newNotifications() async -> [AppNotification] { defer { next = [] }; return next }
    func badgeCount() -> Int { 3 }
    func prepareToOpen(_ target: NotificationTarget) { opened = target }
    func perform(_ action: NotificationAction, on target: NotificationTarget, text: String?) async { performed.append((action, text)) }
}

/// A module whose fetch never ends, as a stalled Matrix sync.
@MainActor
private final class StalledSource: NotificationSource {
    let module = ModuleID.messages
    let kinds: [NotificationKind] = []
    func newNotifications() async -> [AppNotification] {
        try? await Task.sleep(for: .seconds(3600))
        return []
    }
    func prepareToOpen(_ target: NotificationTarget) {}
}

@MainActor
struct NotificationHubTests {
    private func hub(clearDelivered: @escaping @MainActor () -> Void = {}) -> (NotificationHub, FakePoster, FakeSource) {
        let defaults = UserDefaults(suiteName: "hub." + UUID().uuidString)!
        let poster = FakePoster()
        let hub = NotificationHub(
            store: NotificationSettingsStore(defaults: defaults), seen: SeenAlerts(defaults: defaults),
            poster: poster, alertRouter: AlertRouter(), clearDelivered: clearDelivered
        )
        let source = FakeSource()
        hub.activity = ActivityLog(directory: FileManager.default.temporaryDirectory.appendingPathComponent("activity-" + UUID().uuidString))
        hub.activate(owner: "account-a")
        hub.register(source)
        return (hub, poster, source)
    }

    @Test func replacingOneKindPreservesOtherPendingAlerts() {
        let higherOrEqual = (0..<63).map { "clock.\($0)" }
        let lowerPriority = (0..<63).map { "tasks.\($0)" }
        #expect(PendingAlertBudget.available(replacing: "calendar.", pending: higherOrEqual + ["calendar.1"]) == 1)
        #expect(PendingAlertBudget.available(replacing: "calendar.", pending: higherOrEqual + ["groupCalendar.1"]) == 0)
        // Decision B6: lower-priority alerts never crowd out Calendar slots.
        #expect(PendingAlertBudget.available(replacing: "calendar.", pending: lowerPriority) == 64)
        #expect(PendingAlertBudget.available(replacing: "ai.", pending: lowerPriority + lowerPriority) == 0)
        #expect(PendingAlertBudget.available(replacing: "health.goal.", pending: []) == 64)
    }

    @Test func identicalIDsBelongToDifferentAccounts() async {
        let (hub, poster, source) = hub()
        source.next = [note("same")]
        #expect(await hub.collect() == 1)
        hub.activate(owner: "account-b")
        let second = FakeSource()
        hub.register(second)
        second.next = [note("same")]
        #expect(await hub.collect() == 1)
        #expect(poster.posted.count == 2)
    }

    @Test func oldRoundCannotConsumeNewAccountAlerts() async throws {
        let (hub, poster, source) = hub()
        hub.register(StalledSource())
        hub.roundLimit = .seconds(2)
        source.next = [note("old")]
        let old = Task { await hub.collect() }
        for _ in 0..<100 where poster.posted.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        try #require(!poster.posted.isEmpty)
        hub.activate(owner: "account-b")
        let second = FakeSource()
        hub.register(second)
        second.next = [note("fresh")]
        #expect(await hub.collect() == 1)
        _ = await old.value
        #expect(hub.activity.entries.map(\.id) == ["fresh"])
        #expect(poster.posted.last?.identifier == "totality.fresh")
    }

    @Test func postsOnceAndCountsBadges() async {
        let (hub, poster, source) = hub()
        source.next = [note("x"), note("y")]
        #expect(await hub.collect() == 2)
        source.next = [note("x")]
        #expect(await hub.collect() == 0)
        #expect(poster.posted.map(\.identifier) == ["totality.x", "totality.y"] && poster.badge == 3)
        hub.preferences.setBadges(.social, on: false)
        await hub.updateBadge()
        #expect(poster.badge == 0)
    }

    @Test func aStalledModuleDoesntHoldTheRound() async {
        let (hub, poster, source) = hub()
        hub.roundLimit = .milliseconds(200)
        hub.register(StalledSource())
        source.next = [note("s1")]
        #expect(await hub.collect() == 1)
        source.next = [note("s2")]
        #expect(await hub.collect() == 1)
        #expect(poster.posted.map(\.identifier) == ["totality.s1", "totality.s2"])
    }

    @Test func inFrontStillFillsTheActivityList() async {
        let (hub, _, source) = hub()
        hub.isInFront = { true }
        source.next = [note("a1"), note("a2", kind: noisy)]
        #expect(await hub.collect() == 0)
        // The switched-off kind stays out of the list too.
        #expect(hub.activity.entries.map(\.id) == ["a1"])
    }

    @Test func inFrontMarksSeenWithoutPosting() async {
        let (hub, poster, source) = hub()
        hub.isInFront = { true }
        source.next = [note("z")]
        #expect(await hub.collect() == 0)
        hub.isInFront = { false }
        source.next = [note("z")]
        #expect(await hub.collect() == 0 && poster.posted.isEmpty)
    }

    @Test func tapsOpenAndButtonsAct() async {
        let (hub, _, source) = hub()
        let router = hub.alertRouter
        router.reset()
        router.activate(owner: "account-a")
        final class StubOpener: AlertOpening {
            let module = ModuleID.social
            var opened: [NotificationTarget] = []
            func open(_ target: NotificationTarget, request: UUID) async -> AlertOpenResult {
                opened.append(target)
                return .opened
            }
        }
        let opener = StubOpener()
        router.register(opener)
        let target = NotificationTarget(module: .social, kind: "profile", item: "sam", owner: "account-a")
        await hub.respond(to: target, action: nil, text: nil)
        #expect(await router.resolveNow() == .opened || opener.opened == [target])
        #expect(opener.opened.first == target)
        await hub.respond(to: target, action: .approve, text: nil)
        #expect(source.performed.map(\.0) == [.approve])
    }

    @Test func kindsIncludeReminders() {
        let (hub, _, _) = hub()
        #expect(hub.kinds.map(\.id) == ["social.like", "social.friendsPost", "tasks.reminder", "calendar.reminder", "health.calories", "health.protein", "health.steps", "health.workout", "clock.alarm", "clock.timer", "weather.warning", "weather.advisory"])
    }

    @Test func coldLaunchNewestTapWinsAndWaitsForAccountAndOpener() async {
        let defaults = UserDefaults(suiteName: "hub.cold." + UUID().uuidString)!
        let router = AlertRouter()
        let hub = NotificationHub(store: NotificationSettingsStore(defaults: defaults), seen: SeenAlerts(defaults: defaults), poster: FakePoster(), alertRouter: router)
        let first = NotificationTarget(module: .social, kind: "post", item: "first", owner: "account-a")
        let latest = NotificationTarget(module: .social, kind: "post", item: "latest", owner: "account-a")
        await hub.respond(to: first, action: nil, text: nil)
        await hub.respond(to: latest, action: nil, text: nil)
        // Newest tap wins — no queue.
        #expect(router.current?.target == latest)
        final class StubOpener: AlertOpening {
            let module = ModuleID.social
            var opened: [NotificationTarget] = []
            func open(_ target: NotificationTarget, request: UUID) async -> AlertOpenResult {
                opened.append(target)
                return .opened
            }
        }
        let opener = StubOpener()
        router.register(opener)
        hub.activate(owner: "account-a")
        #expect(await router.resolveNow() == .opened || opener.opened == [latest])
        #expect(opener.opened.first == latest)
    }

    @Test func signOutDiscardsPendingRouteAndRejectsPreviousAccountAlerts() async {
        var purges = 0
        let router = AlertRouter()
        let defaults = UserDefaults(suiteName: "hub.signout." + UUID().uuidString)!
        let hub = NotificationHub(store: NotificationSettingsStore(defaults: defaults), seen: SeenAlerts(defaults: defaults), poster: FakePoster(), alertRouter: router, clearDelivered: { purges += 1 })
        hub.activate(owner: "account-a")
        let stale = NotificationTarget(module: .social, kind: "profile", item: "sam", owner: "account-a")
        await hub.respond(to: stale, action: .approve, text: nil)
        await hub.respond(to: stale, action: nil, text: nil)
        hub.resetAccount()
        #expect(purges == 1)
        hub.activate(owner: "account-b")
        let replacement = FakeSource()
        hub.register(replacement)
        await hub.respond(to: stale, action: .approve, text: nil)
        await hub.respond(to: stale, action: nil, text: nil)
        let legacy = NotificationTarget(module: .tasks, kind: "task", item: UUID().uuidString)
        await hub.respond(to: legacy, action: nil, text: nil)
        #expect(router.current == nil)
        #expect(replacement.opened == nil && replacement.performed.isEmpty)
        #expect(NotificationTarget(userInfo: stale.userInfo) == stale)
    }

    @Test func accountSwitchClearsDeliveredAlertsAndPendingRoute() async {
        var purges = 0
        let router = AlertRouter()
        let defaults = UserDefaults(suiteName: "hub.switch." + UUID().uuidString)!
        let hub = NotificationHub(store: NotificationSettingsStore(defaults: defaults), seen: SeenAlerts(defaults: defaults), poster: FakePoster(), alertRouter: router, clearDelivered: { purges += 1 })
        hub.activate(owner: "account-a")
        let target = NotificationTarget(module: .social, kind: "post", item: "post-a", owner: "account-a")
        await hub.respond(to: target, action: nil, text: nil)
        hub.activate(owner: "account-b")
        #expect(purges == 1)
        #expect(hub.owner == "account-b" && router.current == nil && hub.sources.isEmpty)
    }

    @Test func coldMailTapWaitsUntilMailboxOpenerRegisters() async {
        let defaults = UserDefaults(suiteName: "hub.mail." + UUID().uuidString)!
        let router = AlertRouter()
        let hub = NotificationHub(store: NotificationSettingsStore(defaults: defaults), seen: SeenAlerts(defaults: defaults), poster: FakePoster(), alertRouter: router)
        let target = NotificationTarget(module: .mail, kind: "conversation", item: UUID().uuidString, owner: "account-a")
        await hub.respond(to: target, action: nil, text: nil)
        hub.activate(owner: "account-a")
        #expect(router.current?.target == target)
        final class MailOpener: AlertOpening {
            let module = ModuleID.mail
            var opened: [NotificationTarget] = []
            func open(_ target: NotificationTarget, request: UUID) async -> AlertOpenResult {
                opened.append(target)
                return .opened
            }
        }
        let opener = MailOpener()
        router.register(opener)
        #expect(await router.resolveNow() == .opened)
        #expect(opener.opened == [target])
    }

    @Test func coldLocalActionNeedsAnOwnerAndRejectsOtherActiveAccounts() {
        let defaults = UserDefaults(suiteName: "hub.localAction." + UUID().uuidString)!
        let hub = NotificationHub(store: NotificationSettingsStore(defaults: defaults), seen: SeenAlerts(defaults: defaults), poster: FakePoster())
        let owned = NotificationTarget(module: .tasks, kind: "task", item: UUID().uuidString, owner: "account-a")
        let legacy = NotificationTarget(module: .tasks, kind: "task", item: owned.item)
        #expect(hub.ownerForLocalAction(owned) == "account-a")
        #expect(hub.ownerForLocalAction(legacy) == nil)
        hub.activate(owner: "account-b")
        #expect(hub.ownerForLocalAction(owned) == nil)
        #expect(hub.ownerForLocalAction(legacy) == "account-b")
    }

    @Test func delayedOldResultAndSameSessionReplacementCannotPost() async throws {
        let defaults = UserDefaults(suiteName: "hub.race." + UUID().uuidString)!
        let poster = FakePoster()
        let gatedHub = NotificationHub(store: NotificationSettingsStore(defaults: defaults), seen: SeenAlerts(defaults: defaults), poster: poster, clearDelivered: {})
        gatedHub.activity = ActivityLog(directory: FileManager.default.temporaryDirectory.appendingPathComponent("activity-" + UUID().uuidString))
        gatedHub.activate(owner: "account-a")
        gatedHub.roundLimit = .seconds(2)

        final class GateSource: NotificationSource, @unchecked Sendable {
            let module: ModuleID
            let kinds = [like]
            private var cont: CheckedContinuation<[AppNotification], Never>?
            var isWaiting: Bool { cont != nil }
            init(module: ModuleID) { self.module = module }
            func newNotifications() async -> [AppNotification] {
                await withCheckedContinuation { cont = $0 }
            }
            func release(_ notes: [AppNotification]) {
                cont?.resume(returning: notes)
                cont = nil
            }
            func badgeCount() -> Int { 0 }
            func prepareToOpen(_ target: NotificationTarget) {}
            func perform(_ action: NotificationAction, on target: NotificationTarget, text: String?) async {}
        }

        // Case 1: Same-session source replacement while a second module is waiting must discard the replaced adapter's buffered result.
        let gateA = GateSource(module: .social)
        let gateB = GateSource(module: .mail)
        gatedHub.register(gateA)
        gatedHub.register(gateB)
        let firstRound = Task { await gatedHub.collect() }
        for _ in 0..<100 where !gateA.isWaiting || !gateB.isWaiting { try await Task.sleep(for: .milliseconds(5)) }
        try #require(gateA.isWaiting && gateB.isWaiting)
        let replacement = FakeSource(module: .social)
        gatedHub.register(replacement)
        gateA.release([note("stale-social")])
        gateB.release([note("fresh-mail")])
        #expect(await firstRound.value == 1)
        #expect(poster.posted.map(\.identifier) == ["totality.fresh-mail"])
        #expect(gatedHub.activity.entries.map(\.id) == ["fresh-mail"])

        // Case 2: Same-session source replacement midway through posting a multi-note batch stops remaining notes.
        @MainActor final class SpyPoster: AlertPoster {
            var posted: [PlannedAlert] = []
            var onPost: (@MainActor () -> Void)?
            func post(_ alert: PlannedAlert) async {
                posted.append(alert)
                onPost?()
                onPost = nil
            }
            func setBadge(_ count: Int) async {}
        }
        let spy = SpyPoster()
        let midDefaults = UserDefaults(suiteName: "hub.mid." + UUID().uuidString)!
        let midHub = NotificationHub(store: NotificationSettingsStore(defaults: midDefaults), seen: SeenAlerts(defaults: midDefaults), poster: spy, clearDelivered: {})
        midHub.activity = ActivityLog(directory: FileManager.default.temporaryDirectory.appendingPathComponent("activity-" + UUID().uuidString))
        midHub.activate(owner: "account-a")
        let batchSource = FakeSource(module: .social)
        let early = AppNotification(
            id: "first", kind: like, title: "First", body: "One", isPrivate: false, thread: "t1",
            target: NotificationTarget(module: .social, kind: "post", item: "t1"), date: Date(timeIntervalSince1970: 100)
        )
        let second = AppNotification(
            id: "second", kind: like, title: "Second", body: "Two", isPrivate: false, thread: "t2",
            target: NotificationTarget(module: .social, kind: "post", item: "t2"), date: Date(timeIntervalSince1970: 200)
        )
        batchSource.next = [early, second]
        spy.onPost = { midHub.register(FakeSource(module: .social)) }
        midHub.register(batchSource)
        #expect(await midHub.collect() == 1)
        #expect(spy.posted.map(\.identifier) == ["totality.first"])

        // Case 3: Account switches while an old source is still suspended; delayed yield must not touch new account.
        let oldSource = GateSource(module: .tasks)
        gatedHub.register(oldSource)
        let oldCollect = Task { await gatedHub.collect() }
        for _ in 0..<100 where !oldSource.isWaiting { try await Task.sleep(for: .milliseconds(5)) }
        try #require(oldSource.isWaiting)
        gatedHub.activate(owner: "account-b")
        oldSource.release([note("delayed-from-a")])
        #expect(await oldCollect.value == 0)
        #expect(poster.posted.count == 1)
        #expect(gatedHub.activity.entries.isEmpty)
    }

    @Test func systemRemindersIsolateRemovalInFlightAddAndCleanupAcrossAccounts() async throws {
        final class FakeBackend: NotificationCenterBackend, @unchecked Sendable {
            private let lock = NSLock()
            private var _pending: [String: PendingNotificationInfo] = [:]
            private var _removedPending: [String] = []
            private var _added: [String] = []
            var onPendingRead: (@MainActor @Sendable () -> Void)?
            var onBeforeRemove: (@MainActor @Sendable () -> Void)?
            var onAdd: (@MainActor @Sendable () -> Void)?

            var pendingIDs: [String] { Array(lock.withLock { _pending.keys }).sorted() }
            var removedPending: [String] { lock.withLock { _removedPending } }
            var added: [String] { lock.withLock { _added } }

            func seed(_ id: String, owner: String?, session: String?) {
                lock.withLock { _pending[id] = PendingNotificationInfo(identifier: id, owner: owner, session: session) }
            }
            func owner(of id: String) -> String? { lock.withLock { _pending[id]?.owner } }

            func pendingRequests() async -> [PendingNotificationInfo] {
                if let hook = lock.withLock({ defer { onPendingRead = nil }; return onPendingRead }) {
                    await MainActor.run { hook() }
                }
                return lock.withLock { Array(_pending.values) }
            }
            func removePending(identifiers: [String]) {
                lock.withLock {
                    for id in identifiers {
                        _removedPending.append(id)
                        _pending.removeValue(forKey: id)
                    }
                }
            }
            func removeMatching(identifier: String, expectedOwner: String?, expectedSession: String?) async {
                if let hook = lock.withLock({ defer { onBeforeRemove = nil }; return onBeforeRemove }) {
                    await MainActor.run { hook() }
                }
                lock.withLock {
                    guard let current = _pending[identifier],
                          current.session == expectedSession,
                          expectedSession != nil || current.owner == expectedOwner else { return }
                    _removedPending.append(identifier)
                    _pending.removeValue(forKey: identifier)
                }
            }
            func isAuthorized() async -> Bool { true }
            func add(_ request: UNNotificationRequest) async throws {
                let info = PendingNotificationInfo(
                    identifier: request.identifier,
                    owner: NotificationTarget(userInfo: request.content.userInfo)?.owner,
                    session: request.content.userInfo[DefaultNotificationCenterBackend.sessionUserInfoKey] as? String
                )
                lock.withLock {
                    _added.append(info.identifier)
                    _pending[info.identifier] = info
                }
                if let hook = lock.withLock({ defer { onAdd = nil }; return onAdd }) {
                    await MainActor.run { hook() }
                }
            }
        }

        let defaults = UserDefaults(suiteName: "sysrem.race." + UUID().uuidString)!
        let hub = NotificationHub(store: NotificationSettingsStore(defaults: defaults), seen: SeenAlerts(defaults: defaults), poster: FakePoster(), clearDelivered: {})
        hub.activity = ActivityLog(directory: FileManager.default.temporaryDirectory.appendingPathComponent("activity-" + UUID().uuidString))
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        let reminders = [
            PlannedReminder(id: "calendar.later", fireDate: now.addingTimeInterval(600), title: "Later", body: "", openItem: "later"),
            PlannedReminder(id: "calendar.past", fireDate: now.addingTimeInterval(-30), title: "Past", body: "", openItem: "past"),
            PlannedReminder(id: "other.foreign", fireDate: now.addingTimeInterval(10), title: "Other", body: "", openItem: "foreign"),
            PlannedReminder(id: "calendar.soonest", fireDate: now.addingTimeInterval(120), title: "Soon", body: "", openItem: "soon"),
        ]
        #expect(SystemReminders.eligible(reminders, prefix: "calendar.", room: 1, now: now).map(\.id) == ["calendar.soonest"])

        // 1. Stale Account A scheduler resumes after Account B scheduled -> must not delete Account B's alerts.
        let backend1 = FakeBackend()
        backend1.seed("calendar.b", owner: "account-b", session: "s-b")
        hub.activate(owner: "account-a")
        backend1.onPendingRead = { hub.activate(owner: "account-b") }
        let staleA = SystemReminders(owner: "account-a", backend: backend1, hub: { hub }, now: { now })
        await staleA.replace(with: [PlannedReminder(id: "calendar.a", fireDate: now.addingTimeInterval(120), title: "A", body: "", openItem: "a")])
        #expect(backend1.pendingIDs == ["calendar.b"])
        #expect(backend1.added.isEmpty)

        // 2. Account B overwrites same identifier while A's add suspends -> A's reconciliation preserves B's replacement.
        let backend2 = FakeBackend()
        hub.activate(owner: "account-a")
        backend2.onAdd = {
            hub.activate(owner: "account-b")
            backend2.seed("calendar.shared", owner: "account-b", session: hub.accountRevision.uuidString)
        }
        let activeA = SystemReminders(owner: "account-a", backend: backend2, hub: { hub }, now: { now })
        await activeA.replace(with: [PlannedReminder(id: "calendar.shared", fireDate: now.addingTimeInterval(120), title: "Shared", body: "", openItem: "x")])
        #expect(backend2.owner(of: "calendar.shared") == "account-b")
        #expect(!backend2.removedPending.contains("calendar.shared"))

        // 3. Delayed sign-out clearPending after rapid Account B sign-in still removes Account A's alerts and spares B's.
        let backend3 = FakeBackend()
        backend3.seed("groupCalendar.a", owner: "account-a", session: "s-a")
        backend3.seed("groupCalendar.b", owner: "account-b", session: "s-b")
        hub.resetAccount()
        hub.activate(owner: "account-b")
        await SystemReminders.clearPending(groups: true, departingOwner: "account-a", backend: backend3, hub: { hub })
        #expect(backend3.pendingIDs == ["groupCalendar.b"])
        #expect(backend3.removedPending == ["groupCalendar.a"])

        // 4. Same-account re-sign-in preserves newly scheduled alerts while clearing prior session leftovers.
        let backend4 = FakeBackend()
        hub.activate(owner: "account-a")
        let freshSession = hub.accountRevision.uuidString
        backend4.seed("calendar.stale", owner: "account-a", session: "old-session")
        backend4.seed("calendar.fresh", owner: "account-a", session: freshSession)
        await SystemReminders.clearPending(groups: false, departingOwner: "account-a", backend: backend4, hub: { hub })
        #expect(backend4.pendingIDs == ["calendar.fresh"])
        #expect(backend4.removedPending == ["calendar.stale"])

        // A snoozed alert has its own identifier and still leaves with the account that snoozed it.
        let snoozes = FakeBackend()
        let request = UNNotificationRequest(identifier: "calendar.a", content: UNMutableNotificationContent(), trigger: nil)
        #expect(NotificationHub.snoozed(request, minutes: 10).identifier.hasPrefix(NotificationHub.snoozePrefix))
        snoozes.seed(NotificationHub.snoozePrefix + "a", owner: "account-a", session: "s-a")
        snoozes.seed(NotificationHub.snoozePrefix + "b", owner: "account-b", session: "s-b")
        hub.activate(owner: "account-b")
        await SystemReminders.clearSnoozed(departingOwner: "account-a", backend: snoozes, hub: { hub })
        #expect(snoozes.pendingIDs == [NotificationHub.snoozePrefix + "b"])

        // 5. Removing Calendar from Home clears both session-tagged and legacy reminders of the active account.
        let backend5 = FakeBackend()
        hub.activate(owner: "account-a")
        let activeSession = hub.accountRevision
        backend5.seed("calendar.active", owner: "account-a", session: activeSession.uuidString)
        backend5.seed("calendar.legacy", owner: "account-a", session: nil)
        await SystemReminders.clearPendingForHiddenModule(
            groups: false, expectedOwner: "account-a", expectedRevision: activeSession, backend: backend5, hub: { hub }
        )
        #expect(backend5.pendingIDs.isEmpty)
        #expect(Set(backend5.removedPending) == ["calendar.active", "calendar.legacy"])

        // 6. Delayed sign-out cleanup leaves B's replacement intact even when A's item was session-tagged or sessionless legacy.
        let backend6 = FakeBackend()
        backend6.seed("calendar.collide", owner: "account-a", session: "s-a")
        backend6.seed("calendar.legacyCollide", owner: "account-a", session: nil)
        hub.resetAccount()
        var overwrote = false
        backend6.onBeforeRemove = {
            overwrote = true
            hub.activate(owner: "account-b")
            backend6.seed("calendar.collide", owner: "account-b", session: hub.accountRevision.uuidString)
            backend6.seed("calendar.legacyCollide", owner: "account-b", session: hub.accountRevision.uuidString)
        }
        await SystemReminders.clearPending(groups: false, departingOwner: "account-a", backend: backend6, hub: { hub })
        #expect(overwrote)
        #expect(backend6.owner(of: "calendar.collide") == "account-b")
        #expect(backend6.owner(of: "calendar.legacyCollide") == "account-b")
        #expect(backend6.removedPending.isEmpty)
    }
}

@MainActor @Suite struct BackgroundWorkTests {
    /// A push during a refresh: the first to end must not close the message store under the other.
    @Test func onlyTheLastToEndClosesUp() async {
        let refresh = AppRefresh()
        var opened = 0, closed = 0
        refresh.beforeBackground = { opened += 1 }
        refresh.afterBackground = { closed += 1 }
        await refresh.beginBackgroundWork()
        await refresh.beginBackgroundWork()
        await refresh.endBackgroundWork()
        #expect(closed == 0 && refresh.isWorkingInBackground)
        await refresh.endBackgroundWork()
        #expect(opened == 2 && closed == 1 && !refresh.isWorkingInBackground)
    }
}
