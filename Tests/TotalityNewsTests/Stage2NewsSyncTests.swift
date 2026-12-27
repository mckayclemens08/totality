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
}
