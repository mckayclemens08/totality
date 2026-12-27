import Foundation
import Testing
import TotalityCore
@testable import TotalityReader

private actor Stage2ReaderRemote: SyncRemote {
    private var rows: [UUID: (SealedObject, String)] = [:]
    private var deleted: Set<UUID> = []

    func forCurrentAccount() async throws -> any SyncRemote { self }

    func list() async throws -> [RemoteRecord] {
        rows.map { RemoteRecord(id: $0.key, kind: $0.value.0.kind, hash: $0.value.1, byteCount: $0.value.0.meta.count + $0.value.0.bodyCount) }
            + deleted.filter { rows[$0] == nil }.map { RemoteRecord(id: $0, kind: .note, hash: nil, byteCount: 0) }
    }

    func fetch(_ id: UUID, reusing local: SealedObject?) async throws -> SealedObject? { rows[id]?.0 }

    func upload(_ object: SealedObject, expected: String?, replacingDeleted: Bool) async throws {
        if let expected, rows[object.id]?.1 != expected { throw SyncError.changedOnServer }
        rows[object.id] = (object, object.hash)
        deleted.remove(object.id)
    }

    func delete(_ id: UUID, expected: String) async throws {
        guard rows[id]?.1 == expected else { throw SyncError.changedOnServer }
        rows[id] = nil
        deleted.insert(id)
    }
}

private final class Stage2ReaderStore: BlobStore, @unchecked Sendable {
    private let lock = NSLock()
    private var blobs: [String: Data] = [:]
    func read(_ name: String) throws -> Data? { lock.withLock { blobs[name] } }
    func write(_ data: Data, as name: String) throws { lock.withLock { blobs[name] = data } }
    func delete(_ name: String) throws { lock.withLock { blobs[name] = nil } }
    func names() throws -> [String] { lock.withLock { Array(blobs.keys) } }
}

private final class Stage2ReaderState: SyncStateStore, @unchecked Sendable {
    private let lock = NSLock()
    private var map: [UUID: String] = [:]
    func load() throws -> [UUID: String] { lock.withLock { map } }
    func save(_ state: [UUID: String]) throws { lock.withLock { map = state } }
}

@Suite("Stage 2 Doc versions sync")
struct Stage2VersionsSyncTests {
    @Test func docVersionsSyncSealedAndRestoreOnSecondDevice() async throws {
        let key = try ContentRootKey.generate()
        let otherKey = try ContentRootKey.generate()
        let remote = Stage2ReaderRemote()

        let vaultA = ReaderVault(store: Stage2ReaderStore(), rootKey: key)
        let note = try await vaultA.createNote(title: "Trip plan", body: "Draft one with tent")
        let version = try #require(try await vaultA.snapshot(note.id, at: Date(timeIntervalSince1970: 1_760_000_000)))
        #expect(version.author == "You")
        _ = try await vaultA.saveNote(note.id, title: "Trip plan", body: "Draft two with hammock", mime: MarkdownText.mime)

        let engineA = SyncEngine(areas: [vaultA], remote: remote, state: Stage2ReaderState())
        let reportA = try await engineA.sync()
        #expect(reportA.uploaded == 3) // note + versions list + version body
        #expect(reportA.failed == 0)

        let vaultB = ReaderVault(store: Stage2ReaderStore(), rootKey: key)
        let engineB = SyncEngine(areas: [vaultB], remote: remote, state: Stage2ReaderState())
        let reportB = try await engineB.sync()
        #expect(reportB.downloaded == 3)
        let versionsB = try await vaultB.versions(of: note.id)
        #expect(versionsB.map(\.id) == [version.id])
        #expect(try await vaultB.versionText(version.id, of: note.id) == "Draft one with tent")

        // User 2 with wrong key cannot decrypt any of the 3 rows.
        let vaultOther = ReaderVault(store: Stage2ReaderStore(), rootKey: otherKey)
        let engineOther = SyncEngine(areas: [vaultOther], remote: remote, state: Stage2ReaderState())
        let reportOther = try await engineOther.sync()
        #expect(reportOther.rejected == 3)
    }
}
