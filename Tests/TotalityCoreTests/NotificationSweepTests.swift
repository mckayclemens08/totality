import Foundation
import Testing
import UserNotifications
@testable import TotalityCore

private let message = NotificationKind(module: .messages, key: "message", name: "New messages", detail: "")

private func note(_ id: String, room: String = "!a:x", at date: Date = Date()) -> AppNotification {
    AppNotification(id: id, kind: message, title: "Ana", body: "Hi", thread: room,
                    target: NotificationTarget(module: .messages, kind: "chat", item: room), date: date)
}

private func suite() -> UserDefaults { UserDefaults(suiteName: "sweep." + UUID().uuidString)! }

@MainActor
private final class ListPoster: AlertPoster {
    var posted: [String] = []
    func post(_ alert: PlannedAlert) async { posted.append(alert.identifier) }
    func setBadge(_ count: Int) async {}
}

/// Answers only when told to, after the round may have closed.
@MainActor
private final class SlowSource: NotificationSource {
    let module = ModuleID.messages
    let kinds = [message]
    private var waiting: CheckedContinuation<[AppNotification], Never>?
    var isWaiting: Bool { waiting != nil }
    func newNotifications() async -> [AppNotification] { await withCheckedContinuation { waiting = $0 } }
    func answer(_ notes: [AppNotification]) { waiting?.resume(returning: notes); waiting = nil }
    func prepareToOpen(_ target: NotificationTarget) {}
}

@MainActor
@Suite(ScratchFolder())
struct NotificationSweepTests {
    @Test func eachAccountHasItsOwnCursorAndTheFirstTakesTheOldOne() {
        let defaults = suite()
        let old = Date(timeIntervalSince1970: 1_790_000_000)
        NotificationCursor("messages", defaults: defaults).date = old
        let ana = NotificationCursor("messages", owner: "ana", defaults: defaults)
        let ben = NotificationCursor("messages", owner: "ben", defaults: defaults)
        #expect(ana.date == old && ben.date == nil)
        ben.date = old.addingTimeInterval(60)
        #expect(NotificationCursor("messages", owner: "ana", defaults: defaults).date == old)
    }

    @Test func onlyAlertsThePushShowedAreLeftAlone() {
        let shown = PushShownAlerts(defaults: suite())
        let at = Date(timeIntervalSince1970: 1_790_000_000)
        #expect(!shown.covers(room: "!a:x", date: at))
        shown.record(room: "!a:x", date: at)
        #expect(shown.covers(room: "!a:x", date: at) && shown.covers(room: "!a:x", date: at.addingTimeInterval(-60)))
        // A later message whose push only woke the app still needs its alert.
        #expect(!shown.covers(room: "!a:x", date: at.addingTimeInterval(30)))
        #expect(!shown.covers(room: "!b:x", date: at) && !shown.covers(room: "!b:x"))
        shown.record(room: "!a:x", date: at.addingTimeInterval(-600))
        #expect(shown.covers(room: "!a:x", date: at))
        shown.clear()
        #expect(!shown.covers(room: "!a:x"))
    }

    @Test func anAnswerAfterTheRoundClosedIsStillPosted() async throws {
        let defaults = suite()
        let poster = ListPoster()
        let hub = NotificationHub(store: NotificationSettingsStore(defaults: defaults), seen: SeenAlerts(defaults: defaults),
                                  poster: poster, clearDelivered: {})
        hub.activity = ActivityLog(directory: ScratchFolder.root.appendingPathComponent("activity-" + UUID().uuidString))
        hub.shownByPush = { _ in false }
        hub.roundLimit = .milliseconds(50)
        hub.activate(owner: "ana")
        let source = SlowSource()
        hub.register(source)
        #expect(await hub.collect() == 0)
        try #require(source.isWaiting)
        source.answer([note("late")])
        for _ in 0..<200 where poster.posted.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(poster.posted == ["totality.late"])

        // The same after a switch of account says nothing.
        #expect(await hub.collect() == 0)
        try #require(source.isWaiting)
        hub.activate(owner: "ben")
        source.answer([note("anas")])
        try await Task.sleep(for: .milliseconds(50))
        #expect(poster.posted == ["totality.late"])
    }

    @Test func tapsOnAlertsWithoutButtonsReachTheHubAndTasksKeepTheirs() {
        #expect(NotificationHub.handles("") && NotificationHub.handles("totality.open"))
        #expect(!NotificationHub.handles("TASK_REMINDER"))
    }

    @Test func aFullPhoneLetsTheLeastUrgentWait() {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        func pending(_ prefix: String, _ count: Int) -> [PendingNotificationInfo] {
            (0..<count).map { PendingNotificationInfo(identifier: "\(prefix)\($0)", owner: "ana", session: nil, fireDate: now.addingTimeInterval(Double($0))) }
        }
        let full = pending("task.", 40) + pending("ai.", 2) + pending("health.goal.", 2) + pending("clock.", 20)
        // Ask's go first, latest first, then Health's.
        #expect(PendingAlertBudget.evictions(for: 3, prefix: "calendar.", pending: full) == ["ai.1", "ai.0", "health.goal.1"])
        #expect(PendingAlertBudget.evictions(for: 1, prefix: "ai.", pending: pending("task.", 64)).isEmpty)
        #expect(PendingAlertBudget.evictions(for: 10, prefix: "calendar.", pending: pending("task.", 54)).isEmpty)
        // Reminders the person set aren't the first to go.
        #expect(AlertPriority.forIdentifier("remindme.x") == .tasks)
        #expect(AlertPriority.forIdentifier("totality.snooze.x") == .calendar)
    }
}
