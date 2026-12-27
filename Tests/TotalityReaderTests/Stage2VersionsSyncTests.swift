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

        // Consecutive syncs converge with zero spurious uploads.
        let stableA = try await engineA.sync()
        #expect(stableA.uploaded == 0)
        #expect(stableA.downloaded == 0)
        let stableB = try await engineB.sync()
        #expect(stableB.uploaded == 0)
        #expect(stableB.downloaded == 0)

        // Concurrent versions on both devices merge cleanly without changedLocally failure.
        _ = try await vaultA.saveNote(note.id, title: "Trip plan", body: "Draft A3", mime: MarkdownText.mime)
        let vA = try #require(try await vaultA.snapshot(note.id, at: Date(timeIntervalSince1970: 1_760_000_100)))
        _ = try await vaultB.saveNote(note.id, title: "Trip plan", body: "Draft B3", mime: MarkdownText.mime)
        let vB = try #require(try await vaultB.snapshot(note.id, at: Date(timeIntervalSince1970: 1_760_000_200)))
        _ = try await engineA.sync()
        let mergeB = try await engineB.sync()
        #expect(mergeB.failed == 0)
        _ = try await engineA.sync()
        let mergedIDs = Set(try await vaultA.versions(of: note.id).map(\.id))
        #expect(mergedIDs.isSuperset(of: [version.id, vA.id, vB.id]))
    }

    @Test func prunedVersionWritesDeletionTombstoneAndDoesNotReturn() async throws {
        let key = try ContentRootKey.generate()
        let remote = Stage2ReaderRemote()
        let vault = ReaderVault(store: Stage2ReaderStore(), rootKey: key)
        let note = try await vault.createNote(title: "Long", body: "start")
        let base = Date(timeIntervalSince1970: 1_760_000_000)

        // Create 22 versions in the same hour > 2 days ago, so the oldest beyond 20 recent gets pruned.
        var created: [DocVersion] = []
        for idx in 0..<22 {
            let stamp = base.addingTimeInterval(Double(idx) * 30)
            _ = try await vault.saveNote(note.id, title: "Long", body: "text \(idx)", mime: MarkdownText.mime)
            let v = try #require(try await vault.snapshot(note.id, at: stamp))
            created.append(v)
        }
        let engine = SyncEngine(areas: [vault], remote: remote, state: Stage2ReaderState())
        _ = try await engine.sync()

        // Snapshot one more version 10 days later; DocVersions.thinned prunes one of the older ones.
        _ = try await vault.saveNote(note.id, title: "Long", body: "final", mime: MarkdownText.mime)
        _ = try await vault.snapshot(note.id, at: base.addingTimeInterval(10 * 86400))
        let keptNow = Set(try await vault.versions(of: note.id).map(\.id))
        let pruned = created.map(\.id).filter { !keptNow.contains($0) }
        #expect(!pruned.isEmpty)

        _ = try await engine.sync()
        let afterSync = Set(try await vault.versions(of: note.id).map(\.id))
        #expect(afterSync == keptNow)
        for gone in pruned {
            #expect(try await remote.fetch(gone, reusing: nil) == nil)
        }
    }

    @Test func fileBackedVersionOver16MBVerifiesAndRestoresOnSecondDevice() async throws {
        let key = try ContentRootKey.generate()
        let vaultA = ReaderVault(store: Stage2ReaderStore(), rootKey: key)
        let vaultB = ReaderVault(store: Stage2ReaderStore(), rootKey: key)

        // Build a 17 MB doc version (larger than SupabaseSyncRemote.inMemoryLimit = 16 MB).
        let chunk = String(repeating: "Trailhead journal line with detailed elevation notes.\n", count: 320_000)
        #expect(chunk.utf8.count > 16 * 1024 * 1024)
        let note = try await vaultA.createNote(title: "Huge", body: chunk)
        let version = try #require(try await vaultA.snapshot(note.id, at: Date(timeIntervalSince1970: 1_760_000_000)))
        let versionObj = try #require(try await vaultA.sealedObject(version.id))
        let listID = key.derivedID(from: "doc-versions:\(note.id.uuidString.lowercased())")
        let listObj = try #require(try await vaultA.sealedObject(listID))

        // Write the sealed version body to a file simulating SupabaseSyncRemote streaming > 16 MB to disk.
        let tmpFile = FileManager.default.temporaryDirectory.appendingPathComponent("stage2-big-version-\(UUID().uuidString).incoming")
        defer { try? FileManager.default.removeItem(at: tmpFile) }
        try #require(versionObj.body).write(to: tmpFile, options: .atomic)
        let fileBacked = SealedObject(id: versionObj.id, kind: .docVersion, meta: versionObj.meta, bodyFile: try SealedFile(reading: tmpFile))

        try await vaultB.store(fileBacked, ifLocalHash: nil)
        try await vaultB.store(listObj, ifLocalHash: nil)
        let restored = try await vaultB.versionText(version.id, of: note.id)
        #expect(restored.utf8.count == chunk.utf8.count)
        #expect(restored.prefix(64) == chunk.prefix(64))
    }
}
