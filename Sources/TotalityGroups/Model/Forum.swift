import Foundation
import TotalityCore

/// The live questions and replies, in room order.
struct Forum: Sendable {
    struct Item: Codable, Equatable, Identifiable, Sendable {
        let id: UUID
        let author: String
        let date: Date
        var topic: UUID?
        var parent: UUID?
        var title: String?
        var tags: [String] = []
        var body: String
        var edited = false
        var lockedBy: String?
        var answer: UUID?
        var markedBy: String?

        var valid: Bool {
            guard ForumPost.label(author, limit: 255), date.timeIntervalSince1970.isFinite else { return false }
            if let lockedBy, !ForumPost.label(lockedBy, limit: 255) { return false }
            if let markedBy, !ForumPost.label(markedBy, limit: 255) { return false }
            if let topic {
                return title == nil && tags.isEmpty && answer == nil && lockedBy == nil && markedBy == nil
                    && ForumPost(kind: .reply, id: id, topic: topic, body: body).valid
            }
            return parent == nil && ForumPost(kind: .topic, id: id, title: title, tags: tags, body: body).valid
        }
    }

    struct ReplyDraft {
        var text = ""
        var parent: Item?

        mutating func confirm(_ post: ForumPost, in forum: Forum) -> String? {
            guard let topic = post.topic, let id = post.id else { return "Your reply wasn't added: invalid reply." }
            if forum.items[id]?.topic == topic {
                self = ReplyDraft()
                return nil
            }
            if forum.items[topic] == nil { return "Your reply wasn't added: the topic was removed." }
            if forum.items[topic]?.lockedBy != nil { return "Your reply wasn't added: the topic is locked." }
            if let parent = post.parent, forum.items[parent]?.topic != topic {
                return "Your reply wasn't added: the reply you responded to was removed."
            }
            return "Your reply wasn't added: it didn't appear after reloading."
        }
    }

    enum Filter: String, CaseIterable {
        case popular = "Popular", new = "New", unanswered = "Unanswered"
    }

    private(set) var items: [UUID: Item] = [:]
    private var counts: [UUID: Int] = [:]
    private var order: [UUID] = []
    private var known = Set<UUID>()
    private var approved = Set<String>()
    private(set) var events: [UUID: [String]] = [:]
    private struct Snapshot {
        let sender: String
        let parts: Int
        let start: Int
        var chunks: [Int: Data] = [:]
    }

    private var pending: [UUID: Snapshot] = [:]
    private var finished = Set<UUID>()
    private(set) var hasUnreadable = false
    // Replay position, the last undecryptable event, and how far complete snapshots cover.
    private var position = 0
    private var lastUnreadable: Int?
    private var covered = -1
    private var badSnapshot = false
    // Removals of items this device hasn't seen yet, by sender. They count only once the item's author is known.
    private var pendingRemovals: [UUID: Set<String>] = [:]

    var tags: [String] {
        var seen = Set<String>()
        return order.compactMap { items[$0] }.flatMap(\.tags).filter { seen.insert($0.lowercased()).inserted }
    }

    func topics(_ filter: Filter, tags: Set<String>, now: Date = .now) -> [Item] {
        let selected = Set(tags.map { $0.lowercased() })
        var counts: [UUID: Int] = [:]
        let start = now.addingTimeInterval(-14 * 86_400)
        for item in items.values where item.date >= start && item.date <= now {
            if let topic = item.topic { counts[topic, default: 0] += 1 }
        }
        return order.compactMap { items[$0] }.filter { item in
            item.topic == nil && (filter != .unanswered || item.answer == nil)
                && selected.isSubset(of: item.tags.map { $0.lowercased() })
        }.sorted { a, b in
            if filter == .popular, counts[a.id] != counts[b.id] {
                return counts[a.id, default: 0] > counts[b.id, default: 0]
            }
            return a.date > b.date
        }
    }

    func replyCount(_ id: UUID) -> Int { counts[id, default: 0] }

    func replies(to topic: Item) -> [Item] {
        let replies = order.compactMap { items[$0] }.filter { $0.topic == topic.id }.sorted { $0.date < $1.date }
        let children = Dictionary(grouping: replies, by: \.parent)
        let threaded = (children[nil] ?? []).flatMap { [$0] + (children[$0.id] ?? []) }
        guard let answer = topic.answer, let pinned = items[answer], pinned.topic == topic.id else { return threaded }
        let branch = [pinned] + (children[answer] ?? [])
        return branch + threaded.filter { $0.id != answer && $0.parent != answer }
    }

    /// A later change of role never changes the authority of an earlier post.
    static func reading(history: SharedRoomHistory, group: Group) -> Forum {
        var forum = Forum()
        guard history.isEncrypted else { return forum }
        var levels: [String: Int] = [:]
        for event in history.events {
            forum.position += 1
            switch event {
            case .roles(let now): levels = now
            case .unreadable: forum.lastUnreadable = forum.position
            case .post(let eventID, let sender, let date, let body):
                guard let role = GroupRole(level: levels[sender] ?? 0), role >= .member,
                      let post = ForumPost.decode(body) else { continue }
                forum.apply(post, sender: sender, admin: role.manages, date: date, event: eventID, restricted: group.adminTags)
            }
        }
        // A locally removed reply may still be marked in a snapshot.
        for id in forum.order {
            if let topic = forum.items[id]?.topic { forum.counts[topic, default: 0] += 1 }
            if let answer = forum.items[id]?.answer, forum.items[answer]?.topic != id {
                forum.items[id]?.answer = nil
                forum.items[id]?.markedBy = nil
            }
        }
        forum.hasUnreadable = forum.badSnapshot || !forum.pending.isEmpty
            || (forum.lastUnreadable.map { $0 > forum.covered } ?? false)
        forum.pending.removeAll()
        forum.finished.removeAll()
        forum.pendingRemovals.removeAll()
        return forum
    }

    private mutating func tags(_ values: [String], admin: Bool, restricted: Bool) -> [String] {
        var seen = Set<String>()
        return values.filter {
            let key = $0.lowercased()
            if admin { approved.insert(key) }
            return (!restricted || approved.contains(key)) && seen.insert(key).inserted
        }
    }

    private mutating func insert(_ original: Item, admin: Bool, restricted: Bool, restoredTopics: Set<UUID> = []) {
        guard !known.contains(original.id) else { return }
        var item = original
        if let topic = item.topic {
            guard let question = items[topic], question.topic == nil, question.lockedBy == nil || restoredTopics.contains(topic) else { return }
            if let parent = item.parent {
                if let reply = items[parent] {
                    guard reply.topic == topic else { return }
                    item.parent = reply.parent ?? parent
                } else {
                    // A parent removed earlier in this history drops the reply. A parent never seen here, such as one
                    // whose creation was redacted after its removal, puts the reply at the top level, the same as
                    // when a parent is removed after its replies.
                    guard !known.contains(parent) else { return }
                    item.parent = nil
                }
            }
        } else {
            item.tags = tags(item.tags, admin: admin, restricted: restricted)
        }
        known.insert(item.id)
        order.append(item.id)
        items[item.id] = item
        if pendingRemovals.removeValue(forKey: item.id)?.contains(item.author) == true {
            remove(item.id)
        }
    }

    private mutating func remove(_ id: UUID) {
        guard let item = items.removeValue(forKey: id) else { return }
        if let topic = item.topic, items[topic]?.answer == id {
            items[topic]?.answer = nil
            items[topic]?.markedBy = nil
        }
        for other in Array(items.values) {
            if other.topic == id { items[other.id] = nil }
            else if other.parent == id { items[other.id]?.parent = nil }
        }
    }

    private mutating func apply(_ post: ForumPost, sender: String, admin: Bool, date: Date, event: String, restricted: Bool) {
        switch post.kind {
        case .topic, .reply:
            guard let id = post.id, !known.contains(id), let body = post.body else { return }
            var item = Item(id: id, author: sender, date: date, body: body)
            if post.kind == .topic {
                item.title = post.title
                item.tags = post.tags ?? []
            } else {
                item.topic = post.topic
                item.parent = post.parent
            }
            insert(item, admin: admin, restricted: restricted)
            if items[id] != nil { events[id] = [event] }
        case .answer, .lock:
            guard let topic = post.topic, let question = items[topic], question.topic == nil,
                  admin || sender == question.author else { return }
            if let locked = post.locked, post.kind == .lock {
                items[topic]?.lockedBy = locked ? sender : nil
            } else {
                guard question.lockedBy == nil else { return }
                if let reply = post.reply, items[reply]?.topic != topic { return }
                items[topic]?.answer = post.reply
                items[topic]?.markedBy = post.reply == nil ? nil : sender
            }
        case .edit:
            guard let id = post.id, var item = items[id], item.author == sender,
                  items[item.topic ?? id]?.lockedBy == nil else { return }
            if item.topic != nil && (post.title != nil || post.tags != nil) { return }
            if let title = post.title { item.title = title }
            if let values = post.tags { item.tags = tags(values, admin: admin, restricted: restricted) }
            if let body = post.body { item.body = body }
            guard item.valid else { return }
            item.edited = true
            items[id] = item
            events[id, default: []].append(event)
        case .remove:
            guard let id = post.id else { return }
            guard let item = items[id] else {
                // Unknown item: an admin's removal is a tombstone. Anyone else's waits until the author is known.
                if admin { known.insert(id) } else if !known.contains(id) { pendingRemovals[id, default: []].insert(sender) }
                return
            }
            guard admin || sender == item.author else { return }
            remove(id)
        case .contentSnapshot:
            guard admin, let id = post.id, !finished.contains(id),
                  let part = post.part, let parts = post.parts, let chunk = post.chunk else { return }
            if pending[id] == nil {
                pending[id] = Snapshot(sender: sender, parts: parts, start: position)
            }
            guard pending[id]?.sender == sender, pending[id]?.parts == parts,
                  pending[id]?.chunks[part] == nil else { return }
            pending[id]?.chunks[part] = chunk
            guard pending[id]?.chunks.count == parts, let snapshot = pending.removeValue(forKey: id) else { return }
            finished.insert(id)
            var data = Data()
            for index in 1...parts {
                guard let bytes = snapshot.chunks[index] else { return }
                data.append(bytes)
            }
            guard let entries = try? JSONDecoder().decode([Item].self, from: data),
                  Self.validSnapshot(entries) else { badSnapshot = true; return }

            var restored = Set<UUID>()
            for item in entries where !known.contains(item.id) {
                insert(item, admin: true, restricted: restricted, restoredTopics: restored)
                if item.topic == nil { restored.insert(item.id) }
            }
            // A snapshot covers what came before its first part, not gaps after it.
            covered = max(covered, snapshot.start)
        }
    }

    private static func validSnapshot(_ entries: [Item]) -> Bool {
        var seen: [UUID: Item] = [:]
        for item in entries {
            guard item.valid, seen[item.id] == nil else { return false }
            if let topic = item.topic {
                guard let question = seen[topic], question.topic == nil else { return false }
                if let parent = item.parent, seen[parent]?.topic != topic { return false }
            }
            seen[item.id] = item
        }
        for item in entries {
            if let answer = item.answer, seen[answer]?.topic != item.id { return false }
        }
        return true
    }

    /// 17,700 bytes become 23,600 base64 characters, leaving room for the JSON envelope.
    func snapshots() throws -> [String] {
        let data = try JSONEncoder().encode(order.compactMap { items[$0] })
        let id = UUID()
        let size = 17_700
        let parts = (data.count + size - 1) / size
        return try (0..<parts).map { index in
            let start = index * size
            let bytes = data[start..<min(start + size, data.count)]
            return try ForumPost(kind: .contentSnapshot, id: id, part: index + 1, parts: parts, chunk: bytes).encoded()
        }
    }
}
