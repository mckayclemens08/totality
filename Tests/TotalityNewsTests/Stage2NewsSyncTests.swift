import Foundation
import Testing
import TotalityCore
@testable import TotalityNews

private actor Stage2NewsRemote: SyncRemote {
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

private final class Stage2NewsStore: BlobStore, @unchecked Sendable {
    private let lock = NSLock()
    private var blobs: [String: Data] = [:]
    func read(_ name: String) throws -> Data? { lock.withLock { blobs[name] } }
    func write(_ data: Data, as name: String) throws { lock.withLock { blobs[name] = data } }
    func delete(_ name: String) throws { lock.withLock { blobs[name] = nil } }
    func names() throws -> [String] { lock.withLock { Array(blobs.keys) } }
}

private final class Stage2NewsState: SyncStateStore, @unchecked Sendable {
    private let lock = NSLock()
    private var map: [UUID: String] = [:]
    func load() throws -> [UUID: String] { lock.withLock { map } }
    func save(_ state: [UUID: String]) throws { lock.withLock { map = state } }
}

@Suite("Stage 2 News choices sync")
struct Stage2NewsSyncTests {
    @Test func followedPublishersAndSavedStoriesSyncWithoutHeadlines() async throws {
        let key = try ContentRootKey.generate()
        let otherKey = try ContentRootKey.generate()
        let remote = Stage2NewsRemote()

        let libA = NewsLibrary(store: Stage2NewsStore(), rootKey: key)
        let extra = NewsSource(name: "Local Paper", url: URL(string: "https://example.com/rss.xml")!)
        let saved = NewsArticle(title: "Saved story", summary: "Summary", source: "Local Paper", url: URL(string: "https://example.com/story")!, date: Date())
        let transient = NewsArticle(title: "Headline only", summary: "Temp", source: "Local Paper", url: URL(string: "https://example.com/temp")!, date: Date())
        _ = try await libA.update { record in
            record.sources.append(extra)
            record.saved = [saved]
            record.latest = [transient]
        }

        let engineA = SyncEngine(areas: [libA], remote: remote, state: Stage2NewsState())
        #expect(try await engineA.sync().uploaded == 1)

        let libB = NewsLibrary(store: Stage2NewsStore(), rootKey: key)
        let engineB = SyncEngine(areas: [libB], remote: remote, state: Stage2NewsState())
        #expect(try await engineB.sync().downloaded == 1)
        let recordB = try await libB.read()
        #expect(recordB.sources.contains(where: { $0.url == extra.url }))
        #expect(recordB.saved.map(\.url) == [saved.url])
        #expect(recordB.latest.isEmpty)

        let libOther = NewsLibrary(store: Stage2NewsStore(), rootKey: otherKey)
        let engineOther = SyncEngine(areas: [libOther], remote: remote, state: Stage2NewsState())
        #expect(try await engineOther.sync().rejected == 1)
    }

    @Test func legacyUntouchedLibraryMergesWithFirstRemoteRecordWithoutLoss() async throws {
        let key = try ContentRootKey.generate()
        let remote = Stage2NewsRemote()
        let storeA = Stage2NewsStore()
        let legacySource = NewsSource(name: "Legacy Feed", url: URL(string: "https://legacy.example/rss")!)
        let legacyStory = NewsArticle(title: "Legacy Saved", summary: "Kept", source: "Legacy Feed", url: URL(string: "https://legacy.example/s1")!, date: Date())
        let remoteSource = NewsSource(name: "Remote Feed", url: URL(string: "https://remote.example/rss")!)

        // Write a pre-sync `.news` blob directly (no `.news-sync` file).
        let legacyID = UUID(uuidString: "5AC06741-B38B-4670-A59B-ACCD67AB39CC")!
        let legacyRecord = NewsRecord(sources: [legacySource], saved: [legacyStory], latest: [])
        let sealedLegacy = try ContentCipher.seal(
            JSONEncoder().encode(legacyRecord),
            key: key.objectKey(for: legacyID, purpose: .news),
            objectID: legacyID
        )
        try storeA.write(sealedLegacy, as: legacyID.uuidString.lowercased() + ".news")

        // Seed remote from Device B first (without Device A having synced yet).
        let libB = NewsLibrary(store: Stage2NewsStore(), rootKey: key)
        _ = try await libB.update { $0.sources = [remoteSource] }
        let engineB = SyncEngine(areas: [libB], remote: remote, state: Stage2NewsState())
        #expect(try await engineB.sync().uploaded == 1)

        // Device A syncs for the first time — must merge, preserving BOTH legacy and remote choices.
        let libA = NewsLibrary(store: storeA, rootKey: key)
        let engineA = SyncEngine(areas: [libA], remote: remote, state: Stage2NewsState())
        _ = try await engineA.sync()
        _ = try await engineA.sync()
        let merged = try await libA.read()
        #expect(merged.sources.contains { $0.url == legacySource.url })
        #expect(merged.sources.contains { $0.url == remoteSource.url })
        #expect(merged.saved.contains { $0.url == legacyStory.url })
    }
}
