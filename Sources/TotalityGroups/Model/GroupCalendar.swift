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

    /// When the event starts and ends on this phone. An all-day event is sent as midnight GMT on its dates,
    /// as Calendar does, so it falls on the same dates in every time zone.
    var begins: Date? { start.map { allDay == true ? AllDayDate.local($0) : $0 } }
    var ends: Date? { end.map { allDay == true ? AllDayDate.local($0) : $0 } }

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

/// An all-day date travels as midnight GMT and shows as local midnight on the same calendar date.
enum AllDayDate {
    private static var gmt: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "GMT") ?? .gmt
        return calendar
    }

    static func wire(_ local: Date, in calendar: Calendar = .current) -> Date {
        gmt.date(from: calendar.dateComponents([.year, .month, .day], from: local)) ?? local
    }

    static func local(_ wire: Date, in calendar: Calendar = .current) -> Date {
        calendar.date(from: gmt.dateComponents([.year, .month, .day], from: wire)) ?? wire
    }
}

struct GroupCalendar: Sendable {
    struct Item: Codable, Equatable, Identifiable, Sendable {
        let id: UUID
        let author: String
        let created: Date
        var post: CalendarPost
        /// Answers each person posted themselves. Only these decide whether an event is on your own calendar.
        var answers: [String: RSVP] = [:]
        /// Answers carried in an admin's catch-up copy, for people who joined later. Shown in the counts
        /// until that person answers again, never taken as anyone's own answer.
        var reported: [String: RSVP] = [:]

        enum CodingKeys: String, CodingKey { case id, author, created, post, answers }

        func count(_ answer: RSVP) -> Int {
            reported.merging(answers) { _, own in own }.values.filter { $0 == answer }.count
        }

        var valid: Bool {
            post.kind == .event && post.id == id && (try? post.encoded()) != nil
                && ForumPost.label(author, limit: 255) && created.timeIntervalSince1970.isFinite
                && answers.keys.allSatisfy { ForumPost.label($0, limit: 255) }
        }
    }

    private(set) var items: [UUID: Item] = [:]
    private(set) var events: [UUID: [String]] = [:]
    private(set) var hasUnreadable = false
    private(set) var cancelled = Set<UUID>()

    init() {}

    /// Events this device saved earlier, for showing.
    init(saved: [Item], reported: [UUID: [String: RSVP]]) {
        for var item in saved {
            item.reported = reported[item.id] ?? [:]
            items[item.id] = item
        }
    }

    /// An answer still waiting to go takes the place of the one already there.
    mutating func answerWaiting(_ event: UUID, _ answer: RSVP, as name: String) {
        items[event]?.answers[name] = answer
    }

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
            case .post(let event, let sender, let date, let body):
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
                    result.events[id, default: []].append(event)
                case .cancel:
                    guard let id = post.id, role.manages || result.items[id]?.author == sender else { continue }
                    result.cancelled.insert(id)
                    result.items[id] = nil
                case .rsvp:
                    guard let id = post.event, result.items[id]?.post.askAnswers == true else { continue }
                    result.items[id]?.answers[sender] = post.answer
                case .contentSnapshot:
                    guard role.manages, let data = snapshots.add(id: post.id, part: post.part, parts: post.parts,
                                                                chunk: post.chunk, sender: sender, event: event) else { continue }
                    guard let entries = try? JSONDecoder().decode([Item].self, from: data),
                          entries.allSatisfy(\.valid), Set(entries.map(\.id)).count == entries.count else {
                        snapshots.rejected()
                        continue
                    }
                    for entry in entries where !result.cancelled.contains(entry.id) {
                        var item = entry
                        // Answers in the copy are the admin's report of them, not each person's own post.
                        item.reported = entry.answers
                        item.answers = [:]
                        if let earlier = result.items[entry.id] {
                            // A copy of an event created before anything seen here says who made it, so an
                            // edit read first never takes over the event. Otherwise what was read stands.
                            guard entry.created < earlier.created else { continue }
                            item.answers = earlier.answers
                        }
                        result.events[entry.id] = snapshots.completedEvents
                        result.items[entry.id] = item
                    }
                }
            }
        }
        result.hasUnreadable = snapshots.hasGap
        return result
    }

    /// The catch-up copy carries everyone's latest answer, own or reported.
    func snapshots(following links: HandoverLinks? = nil) throws -> [String] {
        try ContentSnapshot.parts(items.values.map { item in
            var copy = item
            copy.answers = item.reported.merging(item.answers) { _, own in own }
            return copy
        }, following: links)
    }
}
