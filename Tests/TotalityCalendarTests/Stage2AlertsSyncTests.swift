import Foundation
import Testing
import TotalityCore
@testable import TotalityCalendar

private actor Stage2CalRemote: SyncRemote {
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

private final class Stage2CalStore: BlobStore, @unchecked Sendable {
    private let lock = NSLock()
    private var blobs: [String: Data] = [:]
    func read(_ name: String) throws -> Data? { lock.withLock { blobs[name] } }
    func write(_ data: Data, as name: String) throws { lock.withLock { blobs[name] = data } }
    func delete(_ name: String) throws { lock.withLock { blobs[name] = nil } }
    func names() throws -> [String] { lock.withLock { Array(blobs.keys) } }
}

private final class Stage2CalState: SyncStateStore, @unchecked Sendable {
    private let lock = NSLock()
    private var map: [UUID: String] = [:]
    func load() throws -> [UUID: String] { lock.withLock { map } }
    func save(_ state: [UUID: String]) throws { lock.withLock { map = state } }
}

@Suite("Stage 2 Calendar Google event alerts sync")
struct Stage2AlertsSyncTests {
    @Test func googleEventAlertsSyncSealedAcrossDevices() async throws {
        let key = try ContentRootKey.generate()
        let otherKey = try ContentRootKey.generate()
        let remote = Stage2CalRemote()
        let now = Date(timeIntervalSince1970: 1_760_000_000)

        let bookA = GoogleEventAlertsBook(store: Stage2CalStore(), rootKey: key)
        _ = try await bookA.save(GoogleEventAlerts(entries: [
            "google-acc:cal:evt1": .init(minutes: [15, 60], updatedAt: now),
        ]))
        let engineA = SyncEngine(areas: [bookA], remote: remote, state: Stage2CalState())
        let up = try await engineA.sync()
        #expect(up.uploaded == 1)

        let bookB = GoogleEventAlertsBook(store: Stage2CalStore(), rootKey: key)
        let engineB = SyncEngine(areas: [bookB], remote: remote, state: Stage2CalState())
        let down = try await engineB.sync()
        #expect(down.downloaded == 1)
        #expect(try await bookB.load()?.asDictionary["google-acc:cal:evt1"] == [15, 60])
        // Removed on one, removed on the other, and syncing again brings nothing back.
        _ = try await bookA.save(GoogleEventAlerts(entries: ["google-acc:cal:evt1": .init(minutes: [], updatedAt: now.addingTimeInterval(60))]))
        _ = try await engineA.sync()
        _ = try await engineB.sync()
        _ = try await engineB.sync()
        #expect(try await bookB.load()?.asDictionary.isEmpty == true)

        let bookOther = GoogleEventAlertsBook(store: Stage2CalStore(), rootKey: otherKey)
        let engineOther = SyncEngine(areas: [bookOther], remote: remote, state: Stage2CalState())
        let rej = try await engineOther.sync()
        #expect(rej.rejected == 1)
        #expect(try await bookOther.load() == nil)
    }
}
