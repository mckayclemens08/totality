import Foundation
import TotalityCore

/// Incremental, in-memory (and optionally sealed on-device) index of `[[wikilink]]` connections and `#tags`
/// across Markdown docs. Only docs whose `updatedAt`, `title`, or `folderID` changed are re-read and re-parsed.
public actor NoteLinkIndex {
    public struct OutgoingLink: Codable, Sendable, Equatable {
        public let targetKey: String
        public let target: String
        public let snippet: String
        public let count: Int
    }

    public struct Entry: Codable, Sendable, Equatable {
        public let id: UUID
        public let titleKey: String
        public let folderID: UUID?
        public let updatedAt: Date
        public let outgoing: [OutgoingLink]
        public let tags: [String]
    }

    public struct TagSummary: Identifiable, Equatable, Sendable {
        public let key: String
        public let displayName: String
        public let items: [ReaderItem]

        public var id: String { key }
        public var count: Int { items.count }
    }

    public struct SyncStats: Equatable, Sendable {
        public let parsedCount: Int
        public let removedCount: Int
        public let totalEntries: Int
    }

    private struct Snapshot: Codable, Sendable {
        let entries: [UUID: Entry]
    }

    /// Deterministic object ID for sealing the device-local index snapshot under `ContentCipher`.
    public static let sealedObjectID = UUID(uuidString: "7B8C52E1-6D93-4A2B-9E11-2D63F084A109")!
    public static let blobName = "reader-note-index.sealed"

    private var entries: [UUID: Entry] = [:]

    public init() {}

    /// Restores a sealed index snapshot from `store` if present and readable under `rootKey`.
    public init(store: any BlobStore, rootKey: ContentRootKey) {
        if let sealed = try? store.read(Self.blobName) {
            let key = rootKey.objectKey(for: Self.sealedObjectID, purpose: .metadata)
            if let plain = try? ContentCipher.open(sealed, key: key, objectID: Self.sealedObjectID),
               let snapshot = try? JSONDecoder().decode(Snapshot.self, from: plain) {
                entries = snapshot.entries
            }
        }
    }

    /// Persists the index encrypted under `rootKey` so nothing unsealed ever touches disk.
    public func saveSealed(to store: any BlobStore, rootKey: ContentRootKey) throws {
        let key = rootKey.objectKey(for: Self.sealedObjectID, purpose: .metadata)
        let data = try JSONEncoder().encode(Snapshot(entries: entries))
        let sealed = try ContentCipher.seal(data, key: key, objectID: Self.sealedObjectID)
        try store.write(sealed, as: Self.blobName)
    }

    /// Synchronizes the index incrementally against `items`. Unchanged notes keep their cached entries;
    /// only new or modified notes invoke `readMarkdown`.
    @discardableResult
    public func sync(items: [ReaderItem], readMarkdown: @Sendable (UUID) async throws -> String?) async throws -> SyncStats {
        let notes = items.filter { $0.kind == .note }
        let liveIDs = Set(notes.map(\.id))
        var removed = 0
        for id in entries.keys where !liveIDs.contains(id) {
            entries.removeValue(forKey: id)
            removed += 1
        }
        var parsed = 0
        for note in notes {
            try Task.checkCancellation()
            if let existing = entries[note.id],
               existing.updatedAt == note.updatedAt,
               existing.folderID == note.folderID,
               existing.titleKey == WikiLinks.titleKey(note.title) {
                continue
            }
            guard note.mime == MarkdownText.mime, let text = try await readMarkdown(note.id) else {
                entries[note.id] = Entry(
                    id: note.id,
                    titleKey: WikiLinks.titleKey(note.title),
                    folderID: note.folderID,
                    updatedAt: note.updatedAt,
                    outgoing: [],
                    tags: []
                )
                continue
            }
            entries[note.id] = Self.parseEntry(for: note, markdown: text)
            parsed += 1
        }
        return SyncStats(parsedCount: parsed, removedCount: removed, totalEntries: entries.count)
    }

    /// Immediately updates a single note's indexed links and tags (e.g. right after saving in the editor).
    public func update(item: ReaderItem, markdown: String) {
        guard item.kind == .note else { return }
        entries[item.id] = Self.parseEntry(for: item, markdown: markdown)
    }

    public func remove(_ id: UUID) {
        entries.removeValue(forKey: id)
    }

    public func entry(for id: UUID) -> Entry? {
        entries[id]
    }

    /// Fast backlink lookup from the incremental index, preserving same-folder / newest duplicate-title resolution.
    public func backlinks(to targetID: UUID, in items: [ReaderItem]) -> [WikiLinks.Backlink] {
        let notes = items.filter { $0.kind == .note }
        guard let target = notes.first(where: { $0.id == targetID }) else { return [] }
        let key = WikiLinks.titleKey(target.title)
        guard !key.isEmpty else { return [] }
        let keys = Set([key] + (target.formerTitles ?? []).map(WikiLinks.titleKey))
        let byID = Dictionary(uniqueKeysWithValues: notes.map { ($0.id, $0) })

        var results: [WikiLinks.Backlink] = []
        for (sourceID, entry) in entries where sourceID != targetID {
            guard let sourceItem = byID[sourceID] else { continue }
            // A link leads here by the name it has now or an old one, and by the same rule that follows it:
            // the same folder first, then the newest.
            let matching = entry.outgoing.filter {
                keys.contains($0.targetKey) && WikiLinks.resolve($0.target, in: notes, near: sourceItem.folderID)?.id == targetID
            }
            guard !matching.isEmpty else { continue }
            let totalCount = matching.reduce(0) { $0 + $1.count }
            let snippet = matching.first(where: { !$0.snippet.isEmpty })?.snippet ?? ""
            results.append(WikiLinks.Backlink(item: sourceItem, snippet: snippet, count: totalCount))
        }
        return results.sorted { $0.item.updatedAt > $1.item.updatedAt }
    }

    /// All `#tags` across indexed notes, sorted by frequency descending then alphabetically.
    public func tags(in items: [ReaderItem]) -> [TagSummary] {
        let notesByID = Dictionary(uniqueKeysWithValues: items.filter { $0.kind == .note }.map { ($0.id, $0) })
        var grouped: [String: (display: String, items: [ReaderItem])] = [:]
        for (id, entry) in entries {
            guard let item = notesByID[id] else { continue }
            for rawTag in entry.tags {
                let key = WikiLinks.tagKey(rawTag)
                guard !key.isEmpty else { continue }
                if var bucket = grouped[key] {
                    bucket.items.append(item)
                    grouped[key] = bucket
                } else {
                    grouped[key] = (rawTag, [item])
                }
            }
        }
        return grouped.map { key, value in
            let sortedItems = value.items.sorted { $0.updatedAt > $1.updatedAt }
            return TagSummary(key: key, displayName: value.display, items: sortedItems)
        }
        .sorted { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            return lhs.key.localizedStandardCompare(rhs.key) == .orderedAscending
        }
    }

    /// Notes containing a given `#tag` (case-insensitive).
    public func notes(withTag tag: String, in items: [ReaderItem]) -> [ReaderItem] {
        let wanted = WikiLinks.tagKey(tag)
        guard !wanted.isEmpty else { return [] }
        let notesByID = Dictionary(uniqueKeysWithValues: items.filter { $0.kind == .note }.map { ($0.id, $0) })
        return entries.compactMap { id, entry -> ReaderItem? in
            guard let item = notesByID[id], entry.tags.contains(where: { WikiLinks.tagKey($0) == wanted }) else { return nil }
            return item
        }
        .sorted { $0.updatedAt > $1.updatedAt }
    }

    /// Extracts outgoing wikilink groups and `#tags` from one note's Markdown.
    static func parseEntry(for item: ReaderItem, markdown: String) -> Entry {
        let links = WikiLinks.links(in: markdown).filter { !$0.target.isEmpty }
        var grouped: [String: (target: String, count: Int)] = [:]
        var order: [String] = []
        for link in links {
            let key = WikiLinks.titleKey(link.target)
            guard !key.isEmpty else { continue }
            if var existing = grouped[key] {
                existing.count += 1
                grouped[key] = existing
            } else {
                grouped[key] = (link.target, 1)
                order.append(key)
            }
        }
        let outgoing = order.compactMap { key -> OutgoingLink? in
            guard let info = grouped[key] else { return nil }
            let snippet = WikiLinks.snippet(markdown) { !$0.target.isEmpty && WikiLinks.titleKey($0.target) == key }
            return OutgoingLink(targetKey: key, target: info.target, snippet: snippet, count: info.count)
        }
        return Entry(
            id: item.id,
            titleKey: WikiLinks.titleKey(item.title),
            folderID: item.folderID,
            updatedAt: item.updatedAt,
            outgoing: outgoing,
            tags: WikiLinks.tags(in: markdown)
        )
    }
}
