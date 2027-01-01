import CryptoKit
import Foundation
import TotalityCore

struct SearchRow: Codable, Identifiable, Sendable {
    enum Kind: String, Codable, CaseIterable {
        case messages = "Messages", forum = "Forum", wiki = "Wiki", calendar = "Calendar", documents = "Documents"
    }
    struct ID: Hashable, Codable {
        let room: String
        let event: String
    }
    let id: ID
    let kind: Kind
    let label: String
    let author: String
    let date: Date
    let text: String
    let parent: String?
    let events: [String]
    let expires: Date?
    let words: [String]

    init(_ kind: Kind, channel: GroupChannel, event: String, author: String, date: Date,
         text: String, parent: String? = nil, events: [String] = [], expires: Date? = nil) {
        self.events = events
        self.expires = expires
        id = ID(room: channel.room, event: event)
        self.kind = kind
        label = kind == .messages ? "#" + channel.name : kind.rawValue
        self.author = author
        self.date = date
        self.text = text
        self.parent = parent
        words = Self.tokens(text)
    }

    static func tokens(_ value: String) -> [String] {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    func matches(_ terms: [String]) -> Bool {
        !terms.isEmpty && terms.allSatisfy { term in words.contains { $0.contains(term) } }
    }
}

struct SearchIndex: Codable, Sendable {
    var rows: [SearchRow.ID: SearchRow] = [:]
    var revision = 0
    var recent: [String] = []

    mutating func remove(room: String, event: String) {
        let targets = Set(rows.values.compactMap { row in
            row.id.room == room && (row.id.event == event || row.events.contains(event)) ? row.id.event : nil
        }).union([event])
        rows = rows.filter { id, row in
            id.room != room || (!targets.contains(id.event)
                && !(row.kind == .forum && targets.contains(row.parent ?? "")))
        }
    }

    mutating func remember(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !SearchRow.tokens(trimmed).isEmpty else { return }
        recent.removeAll { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
        recent.insert(trimmed, at: 0)
        recent = Array(recent.prefix(5))
    }

    mutating func replace(_ room: String, with items: [SearchRow]) {
        rows = rows.filter { $0.key.room != room }
        for item in items { rows[item.id] = item }
    }
}

/// Tokenize off the main actor. Reuse words only after the live source confirms the entire row.
actor TranscriptIndex {
    private let channel: GroupChannel
    private let cache: [SearchRow.ID: SearchRow]

    init(channel: GroupChannel, previous: [SearchRow.ID: SearchRow]) {
        self.channel = channel
        cache = previous
    }

    func rows(for lines: [TranscriptLine]) -> [SearchRow] {
        lines.compactMap { line in
            guard case .room(let source, let event) = line.ref.keyRef, source == channel.room else { return nil }
            let id = SearchRow.ID(room: source, event: event)
            let text = line.ref.preview.title
            if let cached = cache[id], cached.kind == .messages, cached.text == text,
               cached.label == "#" + channel.name, cached.parent == line.thread,
               cached.expires == line.expires, cached.author == line.sender, cached.date == line.date { return cached }
            let row = SearchRow(.messages, channel: channel, event: event, author: line.sender,
                                date: line.date, text: text, parent: line.thread, expires: line.expires)
            return row
        }
    }
}

/// One sealed file per group. A delayed page cannot undo a redaction or recreate a departed group.
public actor GroupSearchStore {
    // Account teardown is synchronous. Serialize it with the final atomic rename, never with encoding.
    private final class Lifetime: @unchecked Sendable {
        let lock = NSLock()
        var closed = false
    }
    private nonisolated let lifetime = Lifetime()
    private var closed: Bool { lifetime.lock.withLock { lifetime.closed } }
    private let directory: URL
    private let key: SymmetricKey
    private var routes: [String: Set<String>]?
    private var revisions: [String: Int] = [:]
    private var departed = Set<String>()
    public static let changed = Notification.Name("TotalityGroupSearchRemoved")

    public init(directory: URL, storeKey: Data) {
        self.directory = directory
        key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: storeKey),
                                     info: Data("totality.groups.search.v1".utf8), outputByteCount: 32)
    }

    private func name(_ room: String) -> String {
        SHA256.hash(data: Data(room.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func read<T: Decodable>(_ file: URL, fallback: T) throws -> T {
        guard FileManager.default.fileExists(atPath: file.path) else { return fallback }
        let data = try AES.GCM.open(.init(combined: Data(contentsOf: file)), using: key,
                                    authenticating: Data(file.lastPathComponent.utf8))
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func write(_ value: some Encodable, to file: URL) throws {
        let box = try AES.GCM.seal(JSONEncoder().encode(value), using: key,
                                   authenticating: Data(file.lastPathComponent.utf8))
        guard let data = box.combined else { throw CocoaError(.fileWriteUnknown) }
        try lifetime.lock.withLock {
            guard !lifetime.closed else { throw CancellationError() }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
        }
    }

    private var manifest: URL { directory.appendingPathComponent(".channels") }

    private func channels() throws -> [String: Set<String>] {
        if let routes { return routes }
        let saved = try read(manifest, fallback: [String: Set<String>]())
        routes = saved
        return saved
    }

    private func register(_ group: String, rooms: Set<String>) throws {
        var map = try channels()
        guard map[group] != rooms else { return }
        map[group] = rooms
        try write(map, to: manifest)
        routes = map
    }

    func load(_ room: String) throws -> SearchIndex {
        guard !closed, !departed.contains(room) else { throw CancellationError() }
        var index = try read(directory.appendingPathComponent(name(room)), fallback: SearchIndex())
        index.revision = revisions[room, default: 0]
        return index
    }

    func restore(_ room: String, rooms: Set<String>) throws -> SearchIndex {
        guard !closed, !departed.contains(room) else { throw CancellationError() }
        try register(room, rooms: rooms)
        do { return try load(room) }
        catch {
            guard error is CryptoKitError || error is DecodingError else { throw error }
            try FileManager.default.removeItem(at: directory.appendingPathComponent(name(room)))
            return SearchIndex(revision: revisions[room, default: 0])
        }
    }

    func save(_ index: SearchIndex, in room: String) throws {
        guard !closed, !departed.contains(room) else { throw CancellationError() }
        // A generation per group replaces an unbounded log of removed events.
        guard index.revision == revisions[room, default: 0] else { return }
        var safe = index
        // Timed content and documents live only in the active session.
        safe.rows = safe.rows.filter { $0.value.expires == nil && $0.value.kind != .documents }
        let existing = try channels()[room] ?? []
        try register(room, rooms: existing.union(safe.rows.keys.map(\.room)))
        try write(safe, to: directory.appendingPathComponent(name(room)))
    }

    func remember(_ query: String?, in group: String) throws -> [String] {
        var index = try load(group)
        if let query { index.remember(query) } else { index.recent = [] }
        try save(index, in: group)
        return index.recent
    }

    func commit(_ index: SearchIndex, in group: String) throws {
        var update = index
        update.recent = try load(group).recent
        try save(update, in: group)
    }

    public func redact(room: String, event: String) {
        guard !closed, let map = try? channels() else { return }
        for (group, rooms) in map where rooms.contains(room) {
            purge(group: group, room: room, event: event)
        }
    }

    func removeItem(_ id: UUID, channel: String, group: String) {
        purge(group: group, room: channel, event: id.uuidString)
    }

    private func purge(group: String, room: String, event: String) {
        guard !closed, !departed.contains(group) else { return }
        revisions[group, default: 0] += 1
        do {
            var index = try load(group)
            let count = index.rows.count
            index.remove(room: room, event: event)
            if index.rows.count != count { try save(index, in: group) }
        } catch { discard(group) }
        NotificationCenter.default.post(name: Self.changed, object: self,
            userInfo: ["group": group, "room": room, "event": event])
    }

    private func discard(_ group: String) {
        lifetime.lock.withLock {
            if !lifetime.closed { try? FileManager.default.removeItem(at: directory.appendingPathComponent(name(group))) }
        }
    }

    /// Every channel some saved rows came from.
    func indexedRooms() -> Set<String> {
        (try? channels())?.values.reduce(into: []) { $0.formUnion($1) } ?? []
    }

    /// Takes the saved rows of channels this person can't open any more, and stops a search in flight saving them back.
    func forget(rooms lost: Set<String>) {
        guard !closed, !lost.isEmpty, let map = try? channels() else { return }
        for (group, rooms) in map where !rooms.isDisjoint(with: lost) && !departed.contains(group) {
            revisions[group, default: 0] += 1
            do {
                var index = try load(group)
                index.rows = index.rows.filter { !lost.contains($0.key.room) }
                try write(index, to: directory.appendingPathComponent(name(group)))
                var next = try channels()
                next[group] = rooms.subtracting(lost)
                try write(next, to: manifest)
                routes = next
            } catch { discard(group) }
        }
    }

    func retain(_ rooms: Set<String>) {
        guard !closed else { return }
        departed.subtract(rooms)
        if let map = try? channels() {
            for group in map.keys where !rooms.contains(group) { leave(group) }
        }
        let allowed = Set(rooms.map(name)).union([manifest.lastPathComponent])
        lifetime.lock.withLock {
            guard !lifetime.closed else { return }
            for file in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
                where !allowed.contains(file.lastPathComponent) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    func leave(_ room: String) {
        guard !closed else { return }
        departed.insert(room)
        revisions[room, default: 0] += 1
        discard(room)
        if var map = try? channels() {
            map[room] = nil
            routes = map
            try? write(map, to: manifest)
        }
    }

    public nonisolated func signOut() {
        lifetime.lock.withLock {
            guard !lifetime.closed else { return }
            lifetime.closed = true
            try? FileManager.default.removeItem(at: directory)
        }
    }
}

/// Only the visible prefix crosses to SwiftUI. Pages are matched once against the active query.
actor SearchSession {
    struct Results: Sendable {
        var terms: [String] = []
        var hits: [SearchRow.Kind: [SearchRow]] = [:]
        var more = Set<SearchRow.Kind>()
        var count = 0
        var expiry: Date?
    }

    private var index: SearchIndex
    private var terms: [String] = []
    private var matches: [SearchRow.Kind: [SearchRow]] = [:]
    private var nextExpiry: Date?
    private var pending = Set<SearchRow.ID>()
    private var scanning: String?

    init(revision: Int = 0) { index = SearchIndex(revision: revision) }

    func begin(_ channel: GroupChannel) {
        scanning = channel.room
        pending.removeAll()
    }

    func finish() {
        scanning = nil
        pending.removeAll()
    }

    func remove(room: String, event: String) {
        if scanning == room { pending.insert(.init(room: room, event: event)) }
        index.remove(room: room, event: event)
        rebuild()
    }

    func append(_ rows: [SearchRow]) {
        var changed = Set<SearchRow.Kind>()
        for row in rows where row.expires.map({ $0 > .now }) ?? true {
            guard row.kind == .forum || (!pending.contains(row.id) && !row.events.contains(where: {
                pending.contains(.init(room: row.id.room, event: $0))
            })) else { continue }
            if let expiry = row.expires { nextExpiry = min(nextExpiry ?? expiry, expiry) }
            if index.rows.updateValue(row, forKey: row.id) != nil {
                matches[row.kind]?.removeAll { $0.id == row.id }
            }
            if row.matches(terms) {
                matches[row.kind, default: []].append(row)
                changed.insert(row.kind)
            }
        }
        for kind in changed { matches[kind]?.sort { $0.date > $1.date } }
    }

    func addDocument(room: String, export: GroupDocExport, history: SharedRoomHistory) {
        for event in history.events.reversed() {
            guard case .post(let id, let sender, let date, _) = event else { continue }
            let source = GroupChannel(room: room, name: export.title, order: 0, kind: .doc)
            append([SearchRow(.documents, channel: source, event: id, author: sender, date: date,
                              text: export.title + "\n" + export.text)])
            return
        }
    }

    func add(_ wiki: Wiki, channel: GroupChannel) {
        append(wiki.pages.values.map {
            SearchRow(.wiki, channel: channel, event: $0.id.uuidString, author: $0.author,
                      date: $0.created, text: $0.title + " " + $0.body, events: wiki.events[$0.id] ?? [])
        })
    }

    func add(_ calendar: GroupCalendar, channel: GroupChannel) {
        append(calendar.items.values.map {
            SearchRow(.calendar, channel: channel, event: $0.id.uuidString, author: $0.author,
                      date: $0.post.begins ?? $0.created,
                      text: [$0.post.title, $0.post.place, $0.post.link].compactMap { $0 }.joined(separator: " "),
                      events: calendar.events[$0.id] ?? [])
        })
    }

    func add(_ forum: Forum, channel: GroupChannel) {
        append(forum.items.values.map {
            SearchRow(.forum, channel: channel, event: $0.id.uuidString, author: $0.author, date: $0.date,
                      text: ([$0.title ?? "", $0.body] + $0.tags).joined(separator: " "), parent: $0.topic?.uuidString,
                      events: (forum.events[$0.id] ?? []) + (forum.snapshotEvents[$0.id] ?? []))
        })
        for id in pending { index.remove(room: id.room, event: id.event) }
        if !pending.isEmpty { rebuild() }
    }

    private func rebuild() {
        matches = Dictionary(grouping: index.rows.values.filter { $0.matches(terms) }, by: \.kind)
            .mapValues { $0.sorted { $0.date > $1.date } }
    }

    func results(_ query: String, limits: [SearchRow.Kind: Int], now: Date = .now) -> Results {
        let tokens = SearchRow.tokens(query)
        let expired = nextExpiry.map { $0 <= now } ?? false
        if expired {
            index.rows = index.rows.filter { $0.value.expires.map { $0 > now } ?? true }
            nextExpiry = index.rows.values.compactMap(\.expires).min()
        }
        if terms != tokens || expired {
            terms = tokens
            rebuild()
        }
        var result = Results(terms: terms, count: index.rows.count, expiry: nextExpiry)
        for (kind, rows) in matches where !rows.isEmpty {
            let limit = limits[kind] ?? 50
            result.hits[kind] = Array(rows.prefix(limit))
            if rows.count > limit { result.more.insert(kind) }
        }
        return result
    }

    func commit(to store: GroupSearchStore, group: String) async throws {
        try Task.checkCancellation()
        try await store.commit(index, in: group)
    }
}

struct SearchFailures {
    private(set) var sources: [String] = []

    /// A locked source can still contribute its readable rows. Cancellation stops the whole scan.
    @MainActor static func scan(_ channels: [GroupChannel],
                                read: (GroupChannel) async throws -> Bool,
                                failed: (GroupChannel) -> Void) async throws {
        for channel in channels {
            try Task.checkCancellation()
            do {
                let locked = try await read(channel)
                try Task.checkCancellation()
                if locked { failed(channel) }
            } catch {
                try Task.checkCancellation()
                failed(channel)
            }
        }
    }

    mutating func record(_ source: String) {
        if !sources.contains(source) { sources.append(source) }
    }
}
