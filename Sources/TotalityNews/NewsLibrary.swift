import Foundation
import TotalityCore

struct NewsRecord: Codable, Sendable {
    var sources = NewsSource.defaults
    var saved: [NewsArticle] = []
    var latest: [NewsArticle] = []
    // Optional so a record written before these existed still opens. All three stay on this phone, sealed.
    /// The last top stories that loaded, shown at once next time (GAP-70).
    var top: [NewsArticle]? = nil
    var hidden: [URL]? = nil
    /// The person has been told which services get search words (GAP-47).
    var toldSearch: Bool? = nil
}

/// Followed publishers and saved stories, synced sealed as one record per person (NEWS-01, GAP-38).
/// Ephemeral headline refreshes (`latest`) stay local so devices never conflict-thrash.
struct NewsChoicesRecord: Codable, Equatable, Sendable, MergedRecord {
    struct SourceEntry: Codable, Equatable, Sendable {
        var source: NewsSource
        var updatedAt: Date
    }

    struct SavedEntry: Codable, Equatable, Sendable {
        var article: NewsArticle
        var updatedAt: Date
    }

    var sources: [String: SourceEntry]
    var removedSources: [String: Date]
    var saved: [String: SavedEntry]
    var removedSaved: [String: Date]

    init(
        sources: [String: SourceEntry] = [:],
        removedSources: [String: Date] = [:],
        saved: [String: SavedEntry] = [:],
        removedSaved: [String: Date] = [:]
    ) {
        self.sources = sources
        self.removedSources = removedSources
        self.saved = saved
        self.removedSaved = removedSaved
    }

    static func merged(_ one: NewsChoicesRecord, _ other: NewsChoicesRecord) -> NewsChoicesRecord {
        let removedSources = one.removedSources.merging(other.removedSources, uniquingKeysWith: max)
        var sources: [String: SourceEntry] = [:]
        for (url, entry) in Array(one.sources) + Array(other.sources) {
            if let gone = removedSources[url], gone >= entry.updatedAt { continue }
            if let existing = sources[url], existing.updatedAt > entry.updatedAt { continue }
            sources[url] = entry
        }
        let removedSaved = one.removedSaved.merging(other.removedSaved, uniquingKeysWith: max)
        var saved: [String: SavedEntry] = [:]
        for (url, entry) in Array(one.saved) + Array(other.saved) {
            if let gone = removedSaved[url], gone >= entry.updatedAt { continue }
            if let existing = saved[url], existing.updatedAt > entry.updatedAt { continue }
            saved[url] = entry
        }
        return NewsChoicesRecord(sources: sources, removedSources: removedSources, saved: saved, removedSaved: removedSaved)
    }
}

public actor NewsLibrary {
    private static let id = UUID(uuidString: "5AC06741-B38B-4670-A59B-ACCD67AB39CC")!
    private static let suffix = ".news"
    public static let syncSuffix = ".news-sync"
    public static let sealedPurposes: [String: KeyPurpose] = [suffix: .news, syncSuffix: .news]
    private var name: String { Self.id.uuidString.lowercased() + Self.suffix }
    private let store: any BlobStore
    private let rootKey: ContentRootKey
    private let synced: SealedRecordStore<NewsChoicesRecord>
    private var pending: SealedRecordStore<NewsChoicesRecord>.Pending?
    private var closed = false

    public init(store: any BlobStore, rootKey: ContentRootKey) {
        self.store = store
        self.rootKey = rootKey
        self.synced = SealedRecordStore(
            store: store, rootKey: rootKey, kind: .newsLibrary, label: "news-library",
            suffix: Self.syncSuffix, purpose: .news
        )
    }

    /// Seeds `news_library` once from an untouched legacy `.news` file so existing subscriptions and saved
    /// stories upload before the first sync and are never overwritten by an incoming record (NEWS-01).
    @discardableResult
    private func ensureChoicesSeeded(now: Date = Date()) throws -> NewsChoicesRecord? {
        if let existing = try synced.load() { return existing }
        guard try store.exists(name) else { return nil }
        let local = try readLocal()
        let choices = Self.seededChoices(from: local, now: now)
        try synced.write(choices)
        return choices
    }

    func read() throws -> NewsRecord {
        guard !closed else { throw CancellationError() }
        var local = try readLocal()
        if let choices = try ensureChoicesSeeded() {
            let activeSources = choices.sources.values
                .sorted { $0.source.name.localizedCaseInsensitiveCompare($1.source.name) == .orderedAscending }
                .map(\.source)
            let activeSaved = choices.saved.values
                .sorted { $0.updatedAt > $1.updatedAt }
                .map(\.article)
            local.sources = activeSources
            local.saved = activeSaved
        }
        return local
    }

    func update(_ update: @Sendable (inout NewsRecord) -> Void) throws -> NewsRecord {
        guard !closed else { throw CancellationError() }
        let now = Date()
        let before = try read()
        var record = before
        update(&record)
        let key = rootKey.objectKey(for: Self.id, purpose: .news)
        let sealed = try ContentCipher.seal(JSONEncoder().encode(record), key: key, objectID: Self.id)
        try store.write(sealed, as: name)

        // Persist followed publishers & saved stories into the synced record whenever either changed.
        if record.sources != before.sources || record.saved != before.saved {
            var choices = (try synced.load()) ?? Self.seededChoices(from: before, now: now)
            let beforeSourceURLs = Set(before.sources.map { $0.url.absoluteString })
            let nextSourceURLs = Set(record.sources.map { $0.url.absoluteString })
            for removed in beforeSourceURLs.subtracting(nextSourceURLs) {
                choices.sources[removed] = nil
                choices.removedSources[removed] = now
            }
            for source in record.sources {
                let url = source.url.absoluteString
                if choices.sources[url] == nil || choices.sources[url]?.source != source {
                    choices.sources[url] = .init(source: source, updatedAt: now)
                    choices.removedSources[url] = nil
                }
            }

            let beforeSavedURLs = Set(before.saved.map { $0.url.absoluteString })
            let nextSavedURLs = Set(record.saved.map { $0.url.absoluteString })
            for removed in beforeSavedURLs.subtracting(nextSavedURLs) {
                choices.saved[removed] = nil
                choices.removedSaved[removed] = now
            }
            for article in record.saved {
                let url = article.url.absoluteString
                if let kept = choices.saved[url] {
                    // The text arrives after the save. It moves the entry on without changing its place.
                    guard kept.article.text != article.text || kept.article.linkOnly != article.linkOnly else { continue }
                    choices.saved[url] = .init(article: article, updatedAt: kept.updatedAt.addingTimeInterval(0.001))
                } else {
                    choices.saved[url] = .init(article: article, updatedAt: now)
                    choices.removedSaved[url] = nil
                }
            }
            try synced.write(choices)
        }
        return record
    }

    private func readLocal() throws -> NewsRecord {
        guard let sealed = try store.read(name) else { return NewsRecord() }
        let key = rootKey.objectKey(for: Self.id, purpose: .news)
        let data = try ContentCipher.open(sealed, key: key, objectID: Self.id)
        return try JSONDecoder().decode(NewsRecord.self, from: data)
    }

    private static func seededChoices(from record: NewsRecord, now: Date) -> NewsChoicesRecord {
        var choices = NewsChoicesRecord()
        for source in record.sources {
            choices.sources[source.url.absoluteString] = .init(source: source, updatedAt: now)
        }
        for article in record.saved {
            choices.saved[article.url.absoluteString] = .init(article: article, updatedAt: now)
        }
        return choices
    }

    func close() { closed = true }
}

extension NewsLibrary: SyncArea {
    public nonisolated var kinds: Set<ContentKind> { [.newsLibrary] }

    public func sealedObjectIDs() throws -> [UUID] {
        try? ensureChoicesSeeded()
        return try synced.ids()
    }

    public func sealedHash(of id: UUID) throws -> String? { try synced.object(id)?.hash }

    public func sealedObject(_ id: UUID) throws -> SealedObject? { try synced.object(id) }

    public func verifiedObject(_ id: UUID) throws -> SealedObject? { try synced.verified(id) }

    public func store(_ object: SealedObject, ifLocalHash expected: String?) throws {
        // Before accepting the very first remote record, merge any untouched legacy local choices so
        // subscriptions and saved stories are never wiped out.
        if expected == nil, try synced.load() == nil, try store.exists(name) {
            guard object.kind == .newsLibrary else { throw CryptoError.authenticationFailed }
            guard try sealedHash(of: object.id) == expected else { throw SyncError.changedLocally }
            let key = rootKey.objectKey(for: object.id, purpose: .news)
            let incoming = try JSONDecoder().decode(
                NewsChoicesRecord.self,
                from: ContentCipher.open(object.meta, key: key, objectID: object.id)
            )
            let localChoices = Self.seededChoices(from: try readLocal(), now: .distantPast)
            let merged = NewsChoicesRecord.merged(localChoices, incoming)
            if merged == incoming {
                try store.write(object.meta, as: object.id.uuidString.lowercased() + Self.syncSuffix)
            } else {
                try synced.write(merged)
            }
            return
        }
        try synced.take(object, ifLocalHash: expected, pending: &pending)
    }

    public func removeObject(_ id: UUID, ifLocalHash expected: String) throws {}

    public func deletedObjectIDs() throws -> Set<UUID> { [] }

    public func clearDeletion(_ id: UUID) throws {}

    public func resolveConflict(local: SealedObject, remote: SealedObject) throws -> ConflictResolution {
        pending = try synced.conflict(local: local, remote: remote)
        return .keepRemote
    }

    public func emptyOldTrash() throws {}
}
