import Foundation
import TotalityCore

enum RSVP: String, Codable, CaseIterable, Sendable {
    case going, maybe, no
}

struct CalendarPost: Codable, Equatable, Sendable {
    enum Kind: String, Codable { case event, cancel, rsvp, contentSnapshot }
    var v = 1
    var kind: Kind
    var id: UUID?
    var title: String?
    var start: Date?
    var end: Date?
    var allDay: Bool?
    var place: String?
    var link: String?
    var remindMinutes: Int?
    var askAnswers: Bool?
    var event: UUID?
    var answer: RSVP?
    var part: Int?
    var parts: Int?
    var chunk: Data?

    var reference: ContentRef? {
        guard let link else { return nil }
        return try? JSONDecoder().decode(ContentRef.self, from: Data(link.utf8))
    }

    private var limit: Int { kind == .contentSnapshot ? 24_000 : 40_000 }

    var valid: Bool {
        guard v == 1 else { return false }
        switch kind {
        case .event:
            guard id != nil, let title, ForumPost.label(title, limit: 120),
                  let start, let end, start >= .distantPast, end <= .distantFuture, end > start,
                  allDay != nil, askAnswers != nil else { return false }
            if let place, !ForumPost.label(place, limit: 255) { return false }
            if let remindMinutes, !(0...AlertOffset.longest).contains(remindMinutes) { return false }
            if let link {
                guard link.count <= 2048, let ref = reference else { return false }
                switch (ref.module, ref.kind, ref.keyRef) {
                case (.reader, .note, .crk(let object)) where object == ref.id: break
                case (.messages, .post, .room): break
                default: return false
                }
            }
            return true
        case .cancel: return id != nil
        case .rsvp: return event != nil && answer != nil
        case .contentSnapshot:
            guard let part, let parts, let chunk else { return false }
            return id != nil && part > 0 && part <= parts && !chunk.isEmpty
        }
    }

    func encoded() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let data = try encoder.encode(self)
        guard valid, data.count <= limit else { throw SharedRoomError.failed("Check the event details.") }
        return String(decoding: data, as: UTF8.self)
    }

    static func decode(_ body: String) -> Self? {
        guard body.utf8.count <= 40_000,
              let post = try? JSONDecoder().decode(Self.self, from: Data(body.utf8)),
              body.utf8.count <= post.limit, post.valid else { return nil }
        return post
    }
}

struct GroupCalendar: Sendable {
    struct Item: Codable, Equatable, Identifiable, Sendable {
        let id: UUID
        let author: String
        let created: Date
        var post: CalendarPost
        var answers: [String: RSVP] = [:]

        func count(_ answer: RSVP) -> Int { answers.values.filter { $0 == answer }.count }

        var valid: Bool {
            post.kind == .event && post.id == id && (try? post.encoded()) != nil
                && ForumPost.label(author, limit: 255) && created.timeIntervalSince1970.isFinite
                && answers.keys.allSatisfy { ForumPost.label($0, limit: 255) }
        }
    }

    private(set) var items: [UUID: Item] = [:]
    private(set) var hasUnreadable = false
    private var cancelled = Set<UUID>()

    static func reading(_ history: SharedRoomHistory) -> Self {
        var result = Self()
        guard history.isEncrypted else { return result }
        var levels: [String: Int] = [:]
        var snapshots = ContentSnapshot()
        for event in history.events {
            snapshots.step()
            switch event {
            case .roles(let current): levels = current
            case .unreadable: snapshots.unreadable()
            case .post(_, let sender, let date, let body):
                guard let role = GroupRole(level: levels[sender] ?? 0), role >= .member,
                      let post = CalendarPost.decode(body) else { continue }
                switch post.kind {
                case .event:
                    guard let id = post.id, !result.cancelled.contains(id) else { continue }
                    if var item = result.items[id] {
                        guard role.manages || item.author == sender else { continue }
                        item.post = post
                        result.items[id] = item
                    } else {
                        result.items[id] = Item(id: id, author: sender, created: date, post: post)
                    }
                case .cancel:
                    guard let id = post.id, role.manages || result.items[id]?.author == sender else { continue }
                    result.cancelled.insert(id)
                    result.items[id] = nil
                case .rsvp:
                    guard let id = post.event, result.items[id]?.post.askAnswers == true else { continue }
                    result.items[id]?.answers[sender] = post.answer
                case .contentSnapshot:
                    guard role.manages, let data = snapshots.add(id: post.id, part: post.part, parts: post.parts,
                                                                chunk: post.chunk, sender: sender) else { continue }
                    guard let entries = try? JSONDecoder().decode([Item].self, from: data),
                          entries.allSatisfy(\.valid), Set(entries.map(\.id)).count == entries.count else {
                        snapshots.rejected()
                        continue
                    }
                    for item in entries where result.items[item.id] == nil && !result.cancelled.contains(item.id) {
                        result.items[item.id] = item
                    }
                }
            }
        }
        result.hasUnreadable = snapshots.hasGap
        return result
    }

    func snapshots() throws -> [String] { try ContentSnapshot.parts(Array(items.values)) }
}
