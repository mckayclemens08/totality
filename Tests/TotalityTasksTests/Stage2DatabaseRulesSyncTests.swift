import TotalityUI
import Foundation
import Testing
import TotalityCore
@testable import TotalityTasks

private actor Stage2RulesRemote: SyncRemote {
    private var rows: [UUID: (SealedObject, String)] = [:]
    func forCurrentAccount() async throws -> any SyncRemote { self }
    func list() async throws -> [RemoteRecord] {
        rows.map { RemoteRecord(id: $0.key, kind: $0.value.0.kind, hash: $0.value.1, byteCount: $0.value.0.meta.count) }
    }
    func fetch(_ id: UUID, reusing local: SealedObject?) async throws -> SealedObject? { rows[id]?.0 }
    func upload(_ object: SealedObject, expected: String?, replacingDeleted: Bool) async throws {
        rows[object.id] = (object, object.hash)
    }
    func delete(_ id: UUID, expected: String) async throws { rows[id] = nil }
}

final class Stage2RulesStore: BlobStore, @unchecked Sendable {
    private let lock = NSLock()
    private var blobs: [String: Data] = [:]
    func read(_ name: String) throws -> Data? { lock.withLock { blobs[name] } }
    func write(_ data: Data, as name: String) throws { lock.withLock { blobs[name] = data } }
    func delete(_ name: String) throws { lock.withLock { blobs[name] = nil } }
    func names() throws -> [String] { lock.withLock { Array(blobs.keys) } }
}

private final class Stage2RulesState: SyncStateStore, @unchecked Sendable {
    private let lock = NSLock()
    private var map: [UUID: String] = [:]
    func load() throws -> [UUID: String] { lock.withLock { map } }
    func save(_ state: [UUID: String]) throws { lock.withLock { map = state } }
}

@Suite("Stage 2 Database rules sync")
struct Stage2DatabaseRulesSyncTests {
    @Test func rulesSyncSealedAndPreserveExecutionDevice() async throws {
        let key = try ContentRootKey.generate()
        let otherKey = try ContentRootKey.generate()
        let remote = Stage2RulesRemote()
        let now = Date(timeIntervalSince1970: 1_760_000_000)

        let rule = DBAutomation(
            name: "Ready notice", docID: UUID(), property: UUID(), value: "Ready",
            channelRoom: "!room:usetotality.com", channelName: "general",
            template: "{Title} is ready", enabled: true, updatedAt: now, executionDevice: "McKay’s iPhone"
        )
        let bookA = DatabaseRulesBook(store: Stage2RulesStore(), rootKey: key)
        _ = try await bookA.save(DatabaseRulesRecord(rules: [rule.id.uuidString: rule]))

        let engineA = SyncEngine(areas: [bookA], remote: remote, state: Stage2RulesState())
        #expect(try await engineA.sync().uploaded == 1)

        let bookB = DatabaseRulesBook(store: Stage2RulesStore(), rootKey: key)
        let engineB = SyncEngine(areas: [bookB], remote: remote, state: Stage2RulesState())
        #expect(try await engineB.sync().downloaded == 1)
        let loaded = try #require(try await bookB.load()?.rules[rule.id.uuidString])
        #expect(loaded.name == "Ready notice")
        #expect(loaded.executionDevice == "McKay’s iPhone")

        let bookOther = DatabaseRulesBook(store: Stage2RulesStore(), rootKey: otherKey)
        let engineOther = SyncEngine(areas: [bookOther], remote: remote, state: Stage2RulesState())
        #expect(try await engineOther.sync().rejected == 1)
    }

    @Test @MainActor func legacyRulesSeedOnAttachAndOnlyOwningDeviceEvaluatesTriggers() async throws {
        let key = try ContentRootKey.generate()
        let remote = Stage2RulesRemote()
        let docID = UUID()
        let prop = DBProperty(name: "Status", kind: .select, options: ["To do", "Ready"])
        let row = DBRow(id: UUID(), order: 1, values: [prop.id.uuidString: "To do"])
        let legacyRule = DBAutomation(
            name: "Notify ready", docID: docID, property: prop.id, value: "Ready",
            channelRoom: "!room:usetotality.com", channelName: "general", template: "{Title} ready"
        )
        let dir1 = FileManager.default.temporaryDirectory.appendingPathComponent("db-rules-1-\(UUID().uuidString)")
        let dir2 = FileManager.default.temporaryDirectory.appendingPathComponent("db-rules-2-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir1); try? FileManager.default.removeItem(at: dir2) }

        let auto1 = DatabaseAutomations(folder: dir1, deviceID: "device-one")
        auto1.currentDeviceName = "Phone One"
        auto1.open(owner: "owner-1")
        auto1.save(legacyRule, rows: [row])

        // Attaching book seeds existing rule into sealed sync before initial sync.
        let book1 = DatabaseRulesBook(store: Stage2RulesStore(), rootKey: key)
        await auto1.attachRulesBook(book1)
        let engine1 = SyncEngine(areas: [book1], remote: remote, state: Stage2RulesState())
        #expect(try await engine1.sync().uploaded == 1)

        // Second device pulls rule with distinct device ID.
        let auto2 = DatabaseAutomations(folder: dir2, deviceID: "device-two")
        auto2.currentDeviceName = "Phone Two"
        auto2.open(owner: "owner-1")
        let book2 = DatabaseRulesBook(store: Stage2RulesStore(), rootKey: key)
        let engine2 = SyncEngine(areas: [book2], remote: remote, state: Stage2RulesState())
        #expect(try await engine2.sync().downloaded == 1)
        await auto2.attachRulesBook(book2)
        #expect(auto2.rules.first?.executionDeviceID == "device-one")

        // Change row to "Ready": ONLY owning device-one drafts a waiting post!
        var changedRow = row
        changedRow.values[prop.id.uuidString] = "Ready"
        auto1.observe(docID: docID, rows: [changedRow], properties: [prop])
        auto2.observe(docID: docID, rows: [changedRow], properties: [prop])
        #expect(auto1.runs.count == 1)
        #expect(auto2.runs.isEmpty)
        #expect(auto1.runsOnThisDevice(auto1.rules[0]))
        #expect(!auto2.runsOnThisDevice(auto2.rules[0]))

        // Explicit transfer to replacement phone (device-two) updates ownership and initializes trigger state.
        auto2.transferToThisDevice(auto2.rules[0], rows: [row])
        await auto2.flushSyncedRules()
        #expect(auto2.runsOnThisDevice(auto2.rules[0]))
        #expect(auto2.rules[0].executionDeviceID == "device-two")
        _ = try await engine2.sync()
        _ = try await engine1.sync()
        await auto1.reloadFromSync()
        #expect(!auto1.runsOnThisDevice(auto1.rules[0]))

        // Now ONLY device-two evaluates future automatic triggers.
        auto1.observe(docID: docID, rows: [changedRow], properties: [prop])
        auto2.observe(docID: docID, rows: [changedRow], properties: [prop])
        #expect(auto1.runs.count == 1)
        #expect(auto2.runs.count == 1)
    }

    @Test @MainActor func aRestoredPhoneIsAnotherDeviceAndOldNamesSaySo() throws {
        let defaults = try #require(UserDefaults(suiteName: "totality.tests.\(UUID().uuidString)"))
        // Kept before the iPhone was noted: the first look adopts it.
        defaults.set("kept-id", forKey: "database.automations.deviceID")
        #expect(DatabaseAutomations.stableDeviceID(defaults: defaults, hardware: "one") == "kept-id")
        #expect(DatabaseAutomations.stableDeviceID(defaults: defaults, hardware: "one") == "kept-id")
        let restored = DatabaseAutomations.stableDeviceID(defaults: defaults, hardware: "two")
        #expect(restored != "kept-id")
        #expect(DatabaseAutomations.stableDeviceID(defaults: defaults, hardware: "two") == restored)

        let store = DatabaseAutomations(folder: URL.temporaryDirectory.appending(path: UUID().uuidString), deviceID: restored)
        var rule = DBAutomation(name: "Announce", docID: UUID(), property: UUID(), value: "Done", channelRoom: "!c", channelName: "c", template: "x")
        rule.executionDeviceID = "kept-id"
        rule.executionDevice = "this iPhone"
        #expect(!store.runsOnThisDevice(rule))
        #expect(store.otherDeviceName(rule) == "another device")
        rule.executionDevice = "Sam\u{2019}s iPad"
        #expect(store.otherDeviceName(rule) == "Sam\u{2019}s iPad")
    }

    @Test @MainActor func aDeletedRuleAndItsHistoryWaitOutTheUndo() async {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let automations = DatabaseAutomations(folder: folder, deviceID: "device")
        automations.use(HeldDeletions("test.rule.\(UUID())", wait: .seconds(60)))
        automations.open(owner: "owner")
        let rule = DBAutomation(name: "Announce", docID: UUID(), property: UUID(), value: "Done", channelRoom: "!c", channelName: "c", template: "x")
        automations.save(rule, rows: [])
        automations.removeWithUndo(rule)
        #expect(automations.rules(for: rule.docID).isEmpty)
        automations.held.undo()
        #expect(automations.rules(for: rule.docID).map(\.id) == [rule.id])
        automations.removeWithUndo(rule)
        await automations.held.finish()
        #expect(automations.rules.isEmpty)
    }
}
