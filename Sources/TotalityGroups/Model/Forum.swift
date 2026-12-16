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

    enum Filter: String, CaseIterable {
        case popular = "Popular", new = "New", unanswered = "Unanswered"
    }

    private(set) var items: [UUID: Item] = [:]
    private var counts: [UUID: Int] = [:]
    private var order: [UUID] = []
    private var known = Set<UUID>()
    private var approved = Set<String>()
    private(set) var events: [UUID: [String]] = [:]
    private var pending: [UUID: Data] = [:]
    private(set) var hasUnreadable = false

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
        return [pinned] + threaded.filter { $0.id != answer }
    }

    /// A later change of role never changes the authority of an earlier post.
    static func reading(history: SharedRoomHistory, group: Group) -> Forum {
        var forum = Forum()
        guard history.isEncrypted else { return forum }
        var levels: [String: Int] = [:]
        for event in history.events {
            switch event {
            case .roles(let now): levels = now
            case .unreadable: forum.hasUnreadable = true
            case .post(let eventID, let sender, let date, let body):
                guard let role = GroupRole(level: levels[sender] ?? 0), role >= .member,
                      let post = ForumPost.decode(body) else { continue }
                forum.apply(post, sender: sender, admin: role.manages, date: date, event: eventID, restricted: group.adminTags)
            }
        }
        // A snapshot may name an answer that arrives in a later chunk.
        for id in forum.order {
            if let topic = forum.items[id]?.topic { forum.counts[topic, default: 0] += 1 }
            if let answer = forum.items[id]?.answer, forum.items[answer]?.topic != id {
                forum.items[id]?.answer = nil
                forum.items[id]?.markedBy = nil
            }
        }
        if !forum.pending.isEmpty { forum.hasUnreadable = true }
        forum.pending.removeAll()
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

    private mutating func insert(_ original: Item, admin: Bool, restricted: Bool, snapshot: Bool) {
        guard !known.contains(original.id) else { return }
        var item = original
        if let topic = item.topic {
            guard let question = items[topic], question.topic == nil, snapshot || question.lockedBy == nil else { return }
            if let parent = item.parent {
                guard let reply = items[parent], reply.topic == topic else { return }
                item.parent = reply.parent ?? parent
            }
        } else {
            item.tags = tags(item.tags, admin: admin, restricted: restricted)
        }
        known.insert(item.id)
        order.append(item.id)
        items[item.id] = item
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
            insert(item, admin: admin, restricted: restricted, snapshot: false)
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
            guard let id = post.id, let item = items[id], admin || sender == item.author else { return }
            items[id] = nil
            if let topic = item.topic, items[topic]?.answer == id {
                items[topic]?.answer = nil
                items[topic]?.markedBy = nil
            }
            for other in Array(items.values) {
                if other.topic == id { items[other.id] = nil }
                else if other.parent == id { items[other.id]?.parent = nil }
            }
        case .contentSnapshot:
            guard admin else { return }
            var entries = post.items
            if entries == nil, let id = post.id, let part = post.part {
                var data = pending.removeValue(forKey: id) ?? Data()
                data.append(part)
                guard data.count <= 131_072 else { return }
                guard post.last == true else { pending[id] = data; return }
                guard let item = try? JSONDecoder().decode(Item.self, from: data), item.valid else { return }
                entries = [item]
            }
            for item in entries ?? [] { insert(item, admin: true, restricted: restricted, snapshot: true) }
            hasUnreadable = false
        }
    }

    /// Send parents before children. A long multibyte body may need more than one post.
    func snapshots() throws -> [String] {
        var result: [String] = []
        var batch: [Item] = []
        var size = 0
        for item in order.compactMap({ items[$0] }) {
            let data = try JSONEncoder().encode(item)
            if size + data.count >= 59_000, !batch.isEmpty {
                result.append(try ForumPost(kind: .contentSnapshot, items: batch).encoded())
                batch = []
                size = 0
            }
            if data.count >= 59_000 {
                let id = UUID()
                for start in stride(from: 0, to: data.count, by: 36_000) {
                    let end = min(start + 36_000, data.count)
                    result.append(try ForumPost(kind: .contentSnapshot, id: id, part: data[start..<end], last: end == data.count).encoded())
                }
            } else {
                batch.append(item)
                size += data.count + 1
            }
        }
        if !batch.isEmpty || result.isEmpty { result.append(try ForumPost(kind: .contentSnapshot, items: batch).encoded()) }
        return result
    }
}
