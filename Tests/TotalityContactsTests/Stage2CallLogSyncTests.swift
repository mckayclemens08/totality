import Foundation
import Testing
import TotalityCore
@testable import TotalityContacts

private actor Stage2CallsRemote: SyncRemote {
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

private final class Stage2CallsStore: BlobStore, @unchecked Sendable {
    private let lock = NSLock()
    private var blobs: [String: Data] = [:]
    func read(_ name: String) throws -> Data? { lock.withLock { blobs[name] } }
    func write(_ data: Data, as name: String) throws { lock.withLock { blobs[name] = data } }
    func delete(_ name: String) throws { lock.withLock { blobs[name] = nil } }
    func names() throws -> [String] { lock.withLock { Array(blobs.keys) } }
}

private final class Stage2CallsState: SyncStateStore, @unchecked Sendable {
    private let lock = NSLock()
    private var map: [UUID: String] = [:]
    func load() throws -> [UUID: String] { lock.withLock { map } }
    func save(_ state: [UUID: String]) throws { lock.withLock { map = state } }
}

@Suite("Stage 2 Call history sync")
struct Stage2CallLogSyncTests {
    @Test func callHistorySyncsSealedAndMergesAcrossDevices() async throws {
        let key = try ContentRootKey.generate()
        let otherKey = try ContentRootKey.generate()
        let remote = Stage2CallsRemote()
        let now = Date(timeIntervalSince1970: 1_760_000_000)

        let logA = CallLog(store: Stage2CallsStore(), rootKey: key)
        let call1 = CallRecord(id: UUID(), room: "!r1:usetotality.com", name: "Sam", direction: .outgoing, startedAt: now, duration: 120)
        try await logA.add(call1)
        let engineA = SyncEngine(areas: [logA], remote: remote, state: Stage2CallsState())
        #expect(try await engineA.sync().uploaded == 1)

        let logB = CallLog(store: Stage2CallsStore(), rootKey: key)
        let engineB = SyncEngine(areas: [logB], remote: remote, state: Stage2CallsState())
        #expect(try await engineB.sync().downloaded == 1)
        #expect(await logB.calls().map(\.id) == [call1.id])

        // Concurrent calls on both devices merge without losing either.
        let call2 = CallRecord(id: UUID(), room: "!r2:usetotality.com", name: "Taylor", direction: .missed, startedAt: now.addingTimeInterval(30), duration: nil)
        try await logB.add(call2)
        let call3 = CallRecord(id: UUID(), room: "!r3:usetotality.com", name: "Alex", direction: .incoming, startedAt: now.addingTimeInterval(60), duration: 45)
        try await logA.add(call3)

        _ = try await engineA.sync()
        _ = try await engineB.sync()
        _ = try await engineB.sync()
        let mergedIDs = Set(await logB.calls().map(\.id))
        #expect(mergedIDs.isSuperset(of: [call1.id, call2.id, call3.id]))

        // Wrong key cannot open call history.
        let logOther = CallLog(store: Stage2CallsStore(), rootKey: otherKey)
        let engineOther = SyncEngine(areas: [logOther], remote: remote, state: Stage2CallsState())
        #expect(try await engineOther.sync().rejected == 1)
    }
}
