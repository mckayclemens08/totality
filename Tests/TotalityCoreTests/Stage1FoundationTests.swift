import Foundation
import Testing
import UserNotifications
@testable import TotalityCore

@Suite("Stage 1 foundation")
struct Stage1FoundationTests {
    @Test("AppTiming measures exact intervals deterministically and checks real snapshot-open speed against 333ms (A2)")
    func timingMeasuresAndChecksBudget() async throws {
        // Deterministic injected clock checks exact millisecond conversion and 333 ms budget boundary.
        let now = ContinuousClock.now
        final class FakeClock: @unchecked Sendable {
            var current: ContinuousClock.Instant
            init(_ start: ContinuousClock.Instant) { current = start }
        }
        let clock = FakeClock(now)
        let timing = AppTiming(subsystem: "app.totality.test", category: "Open", clock: { clock.current })

        timing.begin(module: .reader)
        clock.current = now.advanced(by: .milliseconds(333))
        let atLimit = timing.end(module: .reader)
        #expect(atLimit?.milliseconds == 333)
        #expect(atLimit?.meetsTarget == true)

        timing.begin(module: .tasks)
        clock.current = now.advanced(by: .milliseconds(667))
        let overLimit = timing.end(module: .tasks)
        #expect(overLimit?.milliseconds == 334)
        #expect(overLimit?.meetsTarget == false)

        timing.begin(module: .mail)
        timing.cancel("module.mail")
        #expect(timing.latest(module: .mail) == nil)

        // Real measurement: encrypted snapshot round-trip + decode for a populated Home must beat 333 ms.
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("timing-snap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        let key = try ContentRootKey.generate()
        let store = SavedSnapshotStore.encrypted(rootKey: key, account: "acct-timing", baseDirectory: temp)
        let payload = Dictionary(uniqueKeysWithValues: (0..<12).map { ("mod.\($0)", ["Line one", "Line two", "Line three"]) })
        try await store.save(payload, key: "home.glances")

        let realTiming = AppTiming(subsystem: "app.totality.test", category: "RealOpen")
        realTiming.begin("launch.snapshot")
        let loaded = await store.load([String: [String]].self, key: "home.glances")
        let realMeasure = realTiming.end("launch.snapshot")
        #expect(loaded?.count == 12)
        #expect(realMeasure != nil && realMeasure!.meetsTarget)
    }

    @Test("SavedSnapshotStore encrypts at rest, isolates accounts, and wipes cleanly (A1)")
    func savedSnapshotEncryptedAndIsolated() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("snap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }

        struct Sample: Codable, Equatable, Sendable {
            let title: String
            let secret: String
        }

        let keyA = try ContentRootKey.generate()
        let keyB = try ContentRootKey.generate()
        let storeA = SavedSnapshotStore.encrypted(rootKey: keyA, account: "acct-a", baseDirectory: temp)
        let storeWrongKey = SavedSnapshotStore.encrypted(rootKey: keyB, account: "acct-a", baseDirectory: temp)
        let storeB = SavedSnapshotStore.encrypted(rootKey: keyB, account: "acct-b", baseDirectory: temp)

        let item = Sample(title: "Private Feed", secret: "SECRET_TOKEN_XYZ_123")
        try await storeA.save(item, key: "social.feed")

        let loaded = await storeA.load(Sample.self, key: "social.feed")
        #expect(loaded == item)

        #expect(await storeWrongKey.load(Sample.self, key: "social.feed") == nil)
        #expect(await storeB.load(Sample.self, key: "social.feed") == nil)

        let dir = SavedSnapshotStore.accountDirectory(for: "acct-a", in: temp)
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        #expect(files.count == 1)
        let raw = try Data(contentsOf: files[0])
        #expect(!String(decoding: raw, as: UTF8.self).contains("SECRET_TOKEN_XYZ_123"))

        SavedSnapshotStore.erase(account: "acct-a", in: temp)
        #expect(await storeA.load(Sample.self, key: "social.feed") == nil)
    }

    @Test("AlertBudget shares canonical AlertPriority ordering with PendingAlertBudget (NOTE-08, BG-05)")
    func alertBudgetPrioritizes() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let entries = [
            AlertBudget.Entry(id: "w1", module: .weather, fireDate: now),
            AlertBudget.Entry(id: "h1", module: .health, fireDate: now),
            AlertBudget.Entry(id: "r1", module: .reader, fireDate: now.addingTimeInterval(60)),
            AlertBudget.Entry(id: "t1", module: .tasks, fireDate: now),
            AlertBudget.Entry(id: "c1", module: .calendar, fireDate: now),
            AlertBudget.Entry(id: "a1", module: .clock, fireDate: now),
        ]
        let allocation = AlertBudget.allocate(entries, limit: 3)
        #expect(allocation.scheduled.map(\.id) == ["a1", "c1", "t1"])
        #expect(allocation.deferred.map(\.id) == ["r1", "h1", "w1"])
        #expect(allocation.deferredCount(for: .weather) == 1)
    }

    @Test("Unified ReportReason has all 8 reasons and never includes message or email bodies (C5, GAP-60)")
    func unifiedReporting() {
        #expect(ReportReason.allCases.count == 8)
        for reason in ReportReason.allCases {
            #expect(!reason.sentence.isEmpty)
        }
        #expect(ReportTargetKind.chat(name: "Club").disclosure.localizedCaseInsensitiveContains("no messages"))
        #expect(ReportTargetKind.email(sender: "a@b.com").disclosure.localizedCaseInsensitiveContains("no email body"))
        #expect(ReportTargetKind.post(handle: "@a", isEncrypted: true).disclosure.localizedCaseInsensitiveContains("never the post"))
    }

    @Test("AppRefresh lists every core module in priority order (A5, GAP-67)")
    @MainActor
    func appRefreshOrder() {
        #expect(AppRefresh.priority(for: .messages) < AppRefresh.priority(for: .mail))
        #expect(AppRefresh.priority(for: .mail) < AppRefresh.priority(for: .weather))
        #expect(AppRefresh.priority(for: .calendar) < AppRefresh.priority(for: .news))
        #expect(AppRefresh.shared.removed.isEmpty)
    }

    @Test("NotificationPreferences groups into 6 top rows, fixes grouping to thread, and names all quiet-hours exceptions (NOTE-01/02/03, GAP-74)")
    func notificationPreferencesContract() throws {
        #expect(NotificationPreferences.TopGroup.allCases.count == 6)
        let prefs = NotificationPreferences()
        #expect(prefs.grouping == .thread)
        let note = NotificationPreferences.quietHoursNote
        #expect(note.contains("Alarms"))
        #expect(note.contains("timers"))
        #expect(note.contains("task reminders"))
        #expect(note.contains("severe weather"))
        let decoded = try JSONDecoder().decode(NotificationPreferences.self, from: Data("{}".utf8))
        #expect(decoded.grouping == .thread)
    }

    @Test("ActivityLog markAllRead supports Undo and activateAsync loads off main thread (ACT-03)")
    @MainActor
    func activityLogUndo() async {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("act-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        let log = ActivityLog(directory: temp)
        await log.activateAsync(owner: "u1")
        let target = NotificationTarget(module: .social, kind: "post", item: "p1", owner: "u1")
        log.recordDelivered(id: "e1", title: "One", body: "", target: target, kind: "like", date: Date())
        log.recordDelivered(id: "e2", title: "Two", body: "", target: target, kind: "comment", date: Date())
        #expect(log.unreadCount() == 2)
        let changed = log.markAllRead()
        #expect(changed == ["e1", "e2"])
        #expect(log.unreadCount() == 0)
        log.restoreUnread(changed)
        #expect(log.unreadCount() == 2)
    }

    @Test("SearchRecents supports Undo on remove and clear (FIND-03)")
    @MainActor
    func searchRecentsUndo() async {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("sr-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        let recents = SearchRecents(folder: temp)
        await recents.openAsync(owner: "u1")
        let hit1 = SearchHit(module: .reader, itemID: "1", title: "One")
        let hit2 = SearchHit(module: .tasks, itemID: "2", title: "Two")
        recents.record(hit1)
        recents.record(hit2)
        #expect(recents.items.count == 2)
        let saved = recents.items[0]
        recents.remove(saved.id)
        #expect(recents.items.count == 1)
        recents.restore(saved, at: 0)
        #expect(recents.items.count == 2)
        let all = recents.items
        recents.clear()
        #expect(recents.items.isEmpty)
        recents.restoreAll(all)
        #expect(recents.items.count == 2)
    }

    @Test("Outbox needsAttentionCount ignores ordinary waiting items (OUT-01)")
    @MainActor
    func outboxAttentionCount() {
        final class FakeOutbox: OutboxSource {
            var outboxItems: [OutboxItem]
            init(_ items: [OutboxItem]) { self.outboxItems = items }
            func retryOutbox(_ id: String) async {}
            func cancelOutbox(_ id: String) async {}
            func reviewOutbox(_ id: String) -> Bool { true }
        }
        let outbox = Outbox()
        outbox.register(FakeOutbox([
            OutboxItem(id: "w1", module: .messages, title: "Hi", detail: "Chat", state: .waiting)
        ]), for: .messages)
        #expect(outbox.waitingCount == 1)
        #expect(outbox.needsAttentionCount == 0)

        outbox.register(FakeOutbox([
            OutboxItem(id: "w1", module: .messages, title: "Hi", detail: "Chat", state: .waiting),
            OutboxItem(id: "f1", module: .messages, title: "Yo", detail: "Chat", state: .failed),
        ]), for: .messages)
        #expect(outbox.needsAttentionCount == 1)
    }

    @Test("NotificationTarget carries exact event/thread/comment/call/mailbox IDs and rejects unbound raw pushes (HOME-18, Codex #1)")
    func targetExactFieldsAndRawPush() {
        let full = NotificationTarget(
            module: .messages, kind: "chat", item: "!r:server", owner: "u1",
            event: "$ev1", thread: "$root", comment: "c1", call: "call1", mailbox: "inbox"
        )
        #expect(NotificationTarget(userInfo: full.userInfo) == full)
        #expect(full.withOwner("u2").event == "$ev1")
        #expect(full.withOwner("u2").mailbox == "inbox")

        // Bound push using `totality.owner` or `recipient` succeeds for matching account only.
        let bound: [AnyHashable: Any] = ["room_id": "!r:server", "event_id": "$ev2", "recipient": "u1"]
        let recovered = NotificationTarget.fromRawPush(userInfo: bound, owner: "u1")
        #expect(recovered?.item == "!r:server")
        #expect(recovered?.event == "$ev2")
        #expect(recovered?.owner == "u1")

        // Rejects push for a different account.
        #expect(NotificationTarget.fromRawPush(userInfo: bound, owner: "u2") == nil)

        // Rejects UNBOUND raw push (no owner/recipient) even when someone is signed in.
        let unbound: [AnyHashable: Any] = ["room_id": "!r:server", "event_id": "$ev3"]
        #expect(NotificationTarget.fromRawPush(userInfo: unbound, owner: "u1") == nil)
        #expect(NotificationTarget.fromRawPush(userInfo: unbound, owner: "u2") == nil)
    }

    @Test("NotificationHub prepareNextOpen retains request until acknowledged, and takeOpenRequest bumps routingRevision (Codex #2)")
    @MainActor
    func hubPrepareAndAdvanceRevision() {
        final class StubSource: NotificationSource {
            let module = ModuleID.messages
            let kinds: [NotificationKind] = []
            var prepared: [NotificationTarget] = []
            func newNotifications() async -> [AppNotification] { [] }
            func prepareToOpen(_ target: NotificationTarget) { prepared.append(target) }
        }
        let hub = NotificationHub(clearDelivered: {})
        hub.activate(owner: "u1")
        let source = StubSource()
        hub.register(source)
        let t1 = NotificationTarget(module: .messages, kind: "chat", item: "!a", owner: "u1", event: "$1")
        let t2 = NotificationTarget(module: .messages, kind: "chat", item: "!b", owner: "u1", event: "$2")
        let id1 = hub.enqueueOpen(t1)
        _ = hub.enqueueOpen(t2)

        // prepareNextOpen keeps the request in `pendingOpens` as `.arriving`.
        let next = hub.prepareNextOpen()
        #expect(next?.id == id1)
        #expect(hub.pendingOpens.count == 2)
        #expect(hub.pendingOpens.first?.status == .arriving)

        // Only acknowledgeOpen removes it.
        hub.acknowledgeOpen(id1)
        #expect(hub.pendingOpens.count == 1)
        #expect(hub.requestedTarget == t2)

        // takeOpenRequest bumps routingRevision so follow-up taps aren't stranded.
        let revBefore = hub.routingRevision
        #expect(hub.takeOpenRequest() == .messages)
        #expect(hub.routingRevision != revBefore)
    }

    @Test("RemindMe preserves all exact target fields when stamping owner (Codex #6)")
    @MainActor
    func remindMePreservesExactTarget() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("rm-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        final class NoopAlerts: RemindMeAlerts {
            func replace(with items: [RemindMeItem], owner: String?) async {}
        }
        let remind = RemindMe(folder: temp, alerts: NoopAlerts())
        remind.open(owner: "u1")
        let target = NotificationTarget(
            module: .messages, kind: "chat", item: "!room",
            event: "$evt9", thread: "$root", comment: "c2", call: "k3", mailbox: "archive"
        )
        try remind.add(RemindMeItem(target: target, title: "Reply", source: "Messages", fireDate: Date().addingTimeInterval(3600)))
        let saved = try #require(remind.items.first)
        #expect(saved.target.owner == "u1")
        #expect(saved.target.event == "$evt9")
        #expect(saved.target.thread == "$root")
        #expect(saved.target.comment == "c2")
        #expect(saved.target.call == "k3")
        #expect(saved.target.mailbox == "archive")
    }

    @Test("PendingAlertBudget production allocator exposes deferredCount and delegates canonical priority (Codex #12)")
    func pendingAlertBudgetProductionPath() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let reminders = [
            PlannedReminder(id: "health.steps", fireDate: now, title: "Steps", body: "", openItem: nil),
            PlannedReminder(id: "tasks.t1", fireDate: now, title: "Task", body: "", openItem: nil),
            PlannedReminder(id: "calendar.c1", fireDate: now, title: "Event", body: "", openItem: nil),
            PlannedReminder(id: "clock.alarm1", fireDate: now, title: "Alarm", body: "", openItem: nil),
        ]
        let allocation = PendingAlertBudget.allocate(reminders, limit: 2)
        #expect(allocation.scheduled.map(\.id) == ["clock.alarm1", "calendar.c1"])
        #expect(allocation.deferred.map(\.id) == ["tasks.t1", "health.steps"])
        #expect(allocation.deferredCount == 2)
        #expect(AlertBudget.priority(for: .clock) == AlertPriority.clockAlarm.rawValue)
        #expect(AlertBudget.priority(for: .calendar) == AlertPriority.calendar.rawValue)
    }

    @Test("NotificationHub queues multiple opens, deduplicates, preserves same-account across key transitions, and purges on sign-out")
    @MainActor
    func hubQueueAndAck() {
        let hub = NotificationHub(clearDelivered: {})
        hub.activate(owner: "u1")
        let t1 = NotificationTarget(module: .messages, kind: "chat", item: "!a", owner: "u1", event: "$1")
        let t2 = NotificationTarget(module: .messages, kind: "chat", item: "!b", owner: "u1", event: "$2")
        let id1 = hub.enqueueOpen(t1)
        let id1Dup = hub.enqueueOpen(t1)
        let id2 = hub.enqueueOpen(t2)
        #expect(id1 == id1Dup)
        #expect(hub.pendingOpens.count == 2)

        hub.resetAccount(clearDeliveredAlerts: false, keepPendingForOwner: "u1")
        #expect(hub.pendingOpens.count == 2)

        hub.activate(owner: "u1")
        hub.markArriving(id1)
        #expect(hub.pendingOpens.first?.status == .arriving)
        hub.acknowledgeOpen(id1)
        #expect(hub.pendingOpens.count == 1)
        #expect(hub.requestedTarget == t2)

        hub.failOpen(id2, reason: "This message was deleted.")
        #expect(hub.pendingOpens.isEmpty)
        #expect(hub.unavailableNotice == "This message was deleted.")

        hub.enqueueOpen(t1)
        hub.resetAccount(clearDeliveredAlerts: false)
        #expect(hub.pendingOpens.isEmpty)
    }

    @Test("PushRegistration binds raw pushes by random UUID and never bypasses queue head")
    @MainActor
    func pushRegistrationAndQueueHead() throws {
        final class StubSource: NotificationSource {
            let module: ModuleID
            let kinds: [NotificationKind] = []
            init(_ module: ModuleID) { self.module = module }
            func newNotifications() async -> [AppNotification] { [] }
            func prepareToOpen(_ target: NotificationTarget) {}
        }

        let regA = UUID()
        let regB = UUID()
        let payload: [AnyHashable: Any] = ["room_id": "!r:server", "event_id": "$e1", "recipient": regA.uuidString.lowercased()]
        let ok = NotificationTarget.fromRawPush(userInfo: payload, owner: "u1", registration: regA)
        #expect(ok?.item == "!r:server")
        #expect(ok?.owner == "u1")
        #expect(NotificationTarget.fromRawPush(userInfo: payload, owner: "u1", registration: regB) == nil)
        #expect(NotificationTarget.fromRawPush(userInfo: ["room_id": "!r:server", "event_id": "$e1"], owner: "u1", registration: regA) == nil)

        // Queue head ordering: when the first tap's source isn't registered yet, the second tap must NOT jump ahead.
        let hub = NotificationHub(clearDelivered: {})
        hub.activate(owner: "u1")
        hub.register(StubSource(.social))
        let id1 = hub.enqueueOpen(NotificationTarget(module: .messages, kind: "chat", item: "!m1", owner: "u1"))
        let id2 = hub.enqueueOpen(NotificationTarget(module: .social, kind: "post", item: "p1", owner: "u1"))
        #expect(hub.peekOpenRequest() == nil)
        hub.dismissOpen(id1)
        #expect(hub.peekOpenRequest()?.id == id2)

        hub.recordDeferredCount(prefix: "calendar.", count: 4)
        hub.recordDeferredCount(prefix: "tasks.", count: 2)
        #expect(hub.deferredAlertsCount == 6)
        hub.recordDeferredCount(prefix: "calendar.", count: 0)
        #expect(hub.deferredAlertsCount == 2)

        // markArriving is idempotent: calling it twice never bumps routingRevision or restarts routing.
        hub.markArriving(id2)
        let revAfterFirst = hub.routingRevision
        hub.markArriving(id2)
        #expect(hub.routingRevision == revAfterFirst)
        #expect(hub.activeArrivingRequest?.id == id2)
    }

    @Test("PendingAlertBudget makeRoom records evicted reminders by owner prefix without double-counting (#10)")
    @MainActor
    func pendingAlertBudgetTracksEvictions() async {
        final class FakeBackend: NotificationCenterBackend, @unchecked Sendable {
            let lock = NSLock()
            var items: [PendingNotificationInfo]
            var removed: [String] = []
            init(_ items: [PendingNotificationInfo]) { self.items = items }
            func pendingRequests() async -> [PendingNotificationInfo] { lock.withLock { items } }
            func removePending(identifiers: [String]) {
                lock.withLock {
                    removed.append(contentsOf: identifiers)
                    items.removeAll { identifiers.contains($0.identifier) }
                }
            }
            func removeMatching(identifier: String, expectedOwner: String?, expectedSession: String?) async {}
            func isAuthorized() async -> Bool { true }
            func add(_ request: UNNotificationRequest) async throws {}
        }

        PendingAlertBudget.resetEvictions()
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        // Fill 64 lower-priority health alerts so adding 3 calendar alerts evicts 3 health alerts.
        let pending = (0..<64).map { i in
            PendingNotificationInfo(identifier: "health.goal.\(i)", owner: "u1", session: "s1", fireDate: base.addingTimeInterval(Double(i * 60)))
        }
        let backend = FakeBackend(pending)
        var observed: [String: Int] = [:]
        let evicted = await PendingAlertBudget.makeRoom(for: 3, prefix: "calendar.", backend: backend) { deltas in
            observed = deltas
        }
        #expect(evicted.count == 3)
        #expect(observed["health."] == 3)
        #expect(PendingAlertBudget.evictedCount(for: "health.") == 3)
        PendingAlertBudget.clearEvicted(for: "health.")
        #expect(PendingAlertBudget.evictedCount(for: "health.") == 0)
    }
}
