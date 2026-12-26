import Foundation
import Testing
@testable import TotalityCore

@Suite("Stage 1 foundation")
struct Stage1FoundationTests {
    @Test("AppTiming measures intervals and checks the 333ms budget (A2)")
    func timingMeasuresAndChecksBudget() async {
        let timing = AppTiming(subsystem: "app.totality.test", category: "Open")
        timing.begin(module: .reader)
        try? await Task.sleep(for: .milliseconds(10))
        let m = timing.end(module: .reader)
        #expect(m != nil)
        #expect(m!.name == "module.reader")
        #expect(m!.milliseconds >= 0)
        #expect(m!.meetsTarget)
        #expect(timing.latest(module: .reader) == m)

        timing.begin(module: .mail)
        timing.cancel("module.mail")
        #expect(timing.latest(module: .mail) == nil)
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

    @Test("AlertBudget orders Clock > Calendar > Tasks > Remind me > Health > Weather (NOTE-08, BG-05)")
    func alertBudgetPrioritizes() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let entries = [
            AlertBudget.Entry(id: "w1", module: .weather, fireDate: now),
            AlertBudget.Entry(id: "h1", module: .health, fireDate: now),
            AlertBudget.Entry(id: "r1", module: .reader, fireDate: now),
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

    @Test("NotificationTarget carries exact event/thread/comment/call/mailbox IDs and decodes raw pushes safely (HOME-18)")
    func targetExactFieldsAndRawPush() {
        let full = NotificationTarget(
            module: .messages, kind: "chat", item: "!r:server", owner: "u1",
            event: "$ev1", thread: "$root", comment: "c1", call: "call1", mailbox: "inbox"
        )
        #expect(NotificationTarget(userInfo: full.userInfo) == full)

        let raw: [AnyHashable: Any] = ["room_id": "!r:server", "event_id": "$ev2", "totality.owner": "u1"]
        let recovered = NotificationTarget.fromRawPush(userInfo: raw, owner: "u1")
        #expect(recovered?.item == "!r:server")
        #expect(recovered?.event == "$ev2")
        #expect(recovered?.owner == "u1")

        #expect(NotificationTarget.fromRawPush(userInfo: raw, owner: "u2") == nil)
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
}
