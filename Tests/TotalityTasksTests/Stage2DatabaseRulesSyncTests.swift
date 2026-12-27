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

private final class Stage2RulesStore: BlobStore, @unchecked Sendable {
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
}
