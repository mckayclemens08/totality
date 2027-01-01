import Foundation
import TotalityCore

/// One encrypted post about a group agent job, in the group's Calendar room. Older builds read these as calendar
/// posts they don't know and skip them.
struct AgentPost: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        /// Someone turned on Ask in this group, which adds the Agents tab for everyone.
        case agentsOn
        /// Asks the people in `to` for their free and busy times between `start` and `end`.
        case fbRequest
        /// Busy times inside the request's window, and nothing else.
        case fbReply
        case fbDecline
        /// The person who asked stopped the search.
        case fbCancel
        /// The person who asked sent an invite for `slot`.
        case fbDone
        /// Asks the people in `to` a written question, like "What changed this week?". Open until `end`.
        case upRequest
        /// One person's written answer, which they approved on their phone.
        case upReply
        case upDecline
        case upCancel
        /// Busy, free, focusing or hidden, and when that ends. Never why.
        case availability
    }

    struct Span: Codable, Equatable, Hashable, Sendable {
        var start: Date
        var end: Date
    }

    static let maxBytes = 16_000
    static let maxPeople = 20
    static let maxSpans = 200
    static let maxWindow: TimeInterval = 14 * 86_400

    var v = 1
    var kind: Kind
    var id: UUID?
    var title: String?
    var start: Date?
    var end: Date?
    var minutes: Int?
    var to: [String]?
    var busy: [Span]?
    var slot: Date?
    var text: String?

    static let maxQuestion = 280
    static let maxReply = 2_000
    static let maxUpdateWindow: TimeInterval = 14 * 86_400

    static func request(id: UUID = UUID(), title: String, start: Date, end: Date, minutes: Int, to: [String]) -> AgentPost {
        AgentPost(kind: .fbRequest, id: id, title: title, start: start, end: end, minutes: minutes, to: to)
    }

    var isValid: Bool {
        guard v == 1 else { return false }
        switch kind {
        case .agentsOn:
            return id == nil && title == nil && to == nil && busy == nil
        case .fbRequest:
            guard id != nil, let title, !title.isEmpty, title.count <= 120,
                  let start, let end, end > start, end.timeIntervalSince(start) <= Self.maxWindow,
                  let minutes, (5...480).contains(minutes), TimeInterval(minutes * 60) <= end.timeIntervalSince(start),
                  let to, !to.isEmpty, to.count <= Self.maxPeople, Set(to).count == to.count,
                  to.allSatisfy({ !$0.isEmpty && $0.count <= 64 }), busy == nil else { return false }
            return true
        case .fbReply:
            guard id != nil, let busy, busy.count <= Self.maxSpans else { return false }
            return busy.allSatisfy { $0.end > $0.start }
        case .fbDecline, .fbCancel:
            return id != nil && busy == nil
        case .fbDone:
            return id != nil && slot != nil && busy == nil && title.map { !$0.isEmpty && $0.count <= 120 } ?? true
                && minutes.map { (1...43_200).contains($0) } ?? true
        case .upRequest:
            guard id != nil, let text, !text.isEmpty, text.count <= Self.maxQuestion,
                  start == nil, end != nil, title == nil, slot == nil,
                  let to, !to.isEmpty, to.count <= Self.maxPeople, Set(to).count == to.count,
                  to.allSatisfy({ !$0.isEmpty && $0.count <= 64 }), busy == nil, minutes == nil else { return false }
            return true
        case .upReply:
            guard id != nil, let text, !text.isEmpty, text.count <= Self.maxReply, busy == nil else { return false }
            return true
        case .upDecline, .upCancel:
            return id != nil && busy == nil && text == nil
        case .availability:
            return id == nil && title == nil && start == nil && minutes == nil && to == nil && busy == nil && slot == nil
                && GroupAvailability(word: text, until: end) != nil && (end != nil) == (text != "hidden")
        }
    }

    func encoded() throws -> String {
        guard isValid else { throw SharedRoomError.failed("That request can't be sent.") }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(self)
        guard data.count <= Self.maxBytes else { throw SharedRoomError.failed("That request is too large to send.") }
        return String(decoding: data, as: UTF8.self)
    }

    static func decode(_ body: String) -> AgentPost? {
        guard body.utf8.count <= maxBytes, let post = try? JSONDecoder().decode(AgentPost.self, from: Data(body.utf8)),
              post.isValid else { return nil }
        return post
    }
}

/// A written question someone in the group asked a few people. Each answer is written and approved on the
/// phone that sends it; Ask never answers on its own.
public struct UpdateJob: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let author: String
    public let created: Date
    public let question: String
    public internal(set) var to: [String]
    /// Answers stop counting after this.
    public let due: Date
    public internal(set) var answers: [String: String] = [:]
    public internal(set) var declined: Set<String> = []
    public internal(set) var cancelled = false

    public func isOpen(at now: Date) -> Bool { !cancelled && now < due }
    public func hasAnswered(_ username: String) -> Bool { answers[username] != nil || declined.contains(username) }
    public var waiting: [String] { to.filter { !hasAnswered($0) } }
}

/// A free/busy search someone in the group started.
public struct AgentJob: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let author: String
    public let created: Date
    public let title: String
    public let start: Date
    public let end: Date
    public let minutes: Int
    public internal(set) var to: [String]
    /// Busy times each person shared, inside the window. The author's own, when they included it, is here too.
    public internal(set) var replies: [String: [DateInterval]] = [:]
    public internal(set) var declined: Set<String> = []
    public internal(set) var cancelled = false
    /// When the invite the author sent starts.
    public internal(set) var invited: Date?
    /// The title and length on the invite, when its author changed them.
    public internal(set) var inviteTitle: String?
    public internal(set) var inviteMinutes: Int?

    /// The time on the invite.
    public var invitedSlot: DateInterval? {
        invited.map { DateInterval(start: $0, duration: TimeInterval((inviteMinutes ?? minutes) * 60)) }
    }

    public var window: DateInterval { DateInterval(start: start, end: end) }

    /// Still collecting replies: not stopped, no invite yet, and the window hasn't begun.
    public func isOpen(at now: Date) -> Bool { !cancelled && invited == nil && now < start }

    public func hasAnswered(_ username: String) -> Bool { replies[username] != nil || declined.contains(username) }

    public var waiting: [String] { to.filter { !hasAnswered($0) } }
}

/// Agent jobs in one group, read from its Calendar room.
public struct AgentBoard: Equatable, Sendable {
    /// Someone has turned on Ask here, so the group shows an Agents tab.
    public var enabled = false
    public var jobs: [UUID: AgentJob] = [:]
    public var updates: [UUID: UpdateJob] = [:]
    /// The latest status each person shared.
    public var statuses: [String: GroupAvailability] = [:]

    static func reading(_ history: SharedRoomHistory) -> AgentBoard {
        var board = AgentBoard()
        guard history.isEncrypted else { return board }
        var levels: [String: Int] = [:]
        for event in history.events {
            switch event {
            case .roles(let current): levels = current
            case .unreadable: continue
            case .post(_, let sender, let date, let body):
                guard let role = GroupRole(level: levels[sender] ?? 0), role >= .member,
                      let post = AgentPost.decode(body) else { continue }
                board.apply(post, from: sender, at: date)
            }
        }
        return board
    }

    mutating func apply(_ post: AgentPost, from sender: String, at date: Date) {
        switch post.kind {
        case .agentsOn:
            enabled = true
        case .fbRequest:
            guard let id = post.id, updates[id] == nil, let title = post.title, let start = post.start, let end = post.end,
                  let minutes = post.minutes, let to = post.to, !to.contains(sender) else { return }
            if var job = jobs[id] {
                guard job.author == sender, job.isOpen(at: date), job.title == title, job.start == start,
                      job.end == end, job.minutes == minutes, to.count == 1, let name = to.first,
                      !job.to.contains(name), job.to.count < AgentPost.maxPeople else { return }
                job.to.append(name)
                jobs[id] = job
                return
            }
            enabled = true
            jobs[id] = AgentJob(id: id, author: sender, created: date, title: title, start: start, end: end,
                                minutes: minutes, to: to)
        case .fbReply, .fbDecline:
            guard let id = post.id, var job = jobs[id], job.isOpen(at: date),
                  sender == job.author || job.to.contains(sender), !job.hasAnswered(sender) else { return }
            if post.kind == .fbReply {
                // Only what falls inside the window counts; anything else in a reply is dropped.
                job.replies[sender] = FreeBusy.merged((post.busy ?? []).map { DateInterval(start: $0.start, end: $0.end) },
                                                      within: job.window)
            } else {
                guard sender != job.author else { return }
                job.declined.insert(sender)
            }
            jobs[id] = job
        case .fbCancel:
            guard let id = post.id, var job = jobs[id], job.author == sender, job.invited == nil else { return }
            job.cancelled = true
            jobs[id] = job
        case .fbDone:
            guard let id = post.id, var job = jobs[id], job.author == sender, !job.cancelled, job.invited == nil,
                  let slot = post.slot, post.title != nil || job.window.contains(slot) else { return }
            // An invite can carry its own title, time and length: the author may edit the draft first.
            job.invited = slot
            if let title = post.title { job.inviteTitle = title }
            if let minutes = post.minutes { job.inviteMinutes = minutes }
            jobs[id] = job
        case .upRequest:
            guard let id = post.id, jobs[id] == nil, let question = post.text, let due = post.end,
                  due > date, due.timeIntervalSince(date) <= AgentPost.maxUpdateWindow,
                  let to = post.to, !to.contains(sender) else { return }
            if var job = updates[id] {
                guard job.author == sender, job.isOpen(at: date), job.question == question, job.due == due,
                      to.count == 1, let name = to.first, !job.to.contains(name),
                      job.to.count < AgentPost.maxPeople else { return }
                job.to.append(name)
                updates[id] = job
                return
            }
            enabled = true
            updates[id] = UpdateJob(id: id, author: sender, created: date, question: question, to: to, due: due)
        case .upReply, .upDecline:
            guard let id = post.id, var job = updates[id], job.isOpen(at: date), job.to.contains(sender),
                  !job.hasAnswered(sender) else { return }
            if post.kind == .upReply, let text = post.text { job.answers[sender] = text } else { job.declined.insert(sender) }
            updates[id] = job
        case .upCancel:
            guard let id = post.id, var job = updates[id], job.author == sender else { return }
            job.cancelled = true
            updates[id] = job
        case .availability:
            guard let status = GroupAvailability(word: post.text, until: post.end) else { return }
            statuses[sender] = status
        }
    }
}

public enum FreeBusy {
    /// Busy times clipped to `window`, joined where they touch or overlap, earliest first.
    public static func merged(_ spans: [DateInterval], within window: DateInterval) -> [DateInterval] {
        let clipped = spans.compactMap { span -> DateInterval? in
            let start = max(span.start, window.start), end = min(span.end, window.end)
            return end > start ? DateInterval(start: start, end: end) : nil
        }.sorted { $0.start < $1.start }
        var result: [DateInterval] = []
        for span in clipped {
            if let last = result.last, span.start <= last.end {
                result[result.count - 1] = DateInterval(start: last.start, end: max(last.end, span.end))
            } else {
                result.append(span)
            }
        }
        return result
    }

    /// The first `minutes` inside `window` that miss every busy time, on a quarter hour.
    public static func firstOpening(in window: DateInterval, minutes: Int, busy: [DateInterval]) -> DateInterval? {
        let length = TimeInterval(minutes * 60)
        let blocked = merged(busy, within: window)
        var cursor = quarterHour(atOrAfter: window.start)
        while cursor.addingTimeInterval(length) <= window.end {
            let slot = DateInterval(start: cursor, duration: length)
            if let clash = blocked.first(where: { $0.start < slot.end && $0.end > slot.start }) {
                cursor = quarterHour(atOrAfter: clash.end)
            } else {
                return slot
            }
        }
        return nil
    }

    /// Rounds up to the next quarter hour. Every time zone's offset is a multiple of 15 minutes, so this lines up
    /// with the local clock everywhere.
    static func quarterHour(atOrAfter date: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate / 900).rounded(.up) * 900)
    }

    /// "Free from 2:30 to 4 PM. Busy for the rest." in the phone's own time.
    public static func describe(free: [DateInterval], window: DateInterval) -> String {
        guard !free.isEmpty else { return "Busy for all of the requested time." }
        if free == [window] { return "Free for all of the requested time." }
        let style = Date.FormatStyle(date: .omitted, time: .shortened)
        let parts = free.prefix(4).map { "\($0.start.formatted(style)) to \($0.end.formatted(style))" }
        let more = free.count > 4 ? " and \(free.count - 4) more" : ""
        return "Free from \(parts.joined(separator: ", "))\(more). Busy for the rest of the requested time."
    }

    /// Free times inside `window`, for the reply shown on the phone that sent it.
    public static func free(in window: DateInterval, busy: [DateInterval]) -> [DateInterval] {
        var result: [DateInterval] = []
        var cursor = window.start
        for span in merged(busy, within: window) {
            if span.start > cursor { result.append(DateInterval(start: cursor, end: span.start)) }
            cursor = max(cursor, span.end)
        }
        if cursor < window.end { result.append(DateInterval(start: cursor, end: window.end)) }
        return result
    }
}

/// Something Ask did, or was allowed to do, for a group request on this phone.
public struct AgentActivity: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case shared, allowedFuture, declined, revoked, requested, invited, replied, askedUpdate }
    public var id = UUID()
    public var date: Date
    public var kind: Kind
    public var group: String
    public var groupName: String
    /// Who asked, or who was asked.
    public var person: String?
    public var title: String?
    public var window: DateInterval?
    /// What left the phone, in words, when something did.
    public var sent: String?

    public var summary: String {
        switch kind {
        case .shared: "Shared free/busy"
        case .allowedFuture: "Allowed future requests"
        case .declined: "Declined a request"
        case .revoked: "Stopped sharing free/busy"
        case .requested: "Asked for availability"
        case .invited: "Sent an invite"
        case .replied: "Sent a reply"
        case .askedUpdate: "Asked for an update"
        }
    }

    /// The line in Ask's own log, which has to say which group without any names of events.
    public var logLine: String {
        switch kind {
        case .shared: "Shared busy times with \(groupName)"
        case .allowedFuture: "Always sharing busy times with \(groupName)"
        case .declined: "Declined a request in \(groupName)"
        case .revoked: "Stopped sharing busy times with \(groupName)"
        case .requested: "Asked for busy times in \(groupName)"
        case .invited: "Sent an invite from \(groupName)"
        case .replied: "Sent a reply to \(groupName)"
        case .askedUpdate: "Asked \(groupName) for an update"
        }
    }

    /// Something left this phone.
    public var leftThePhone: Bool {
        switch kind {
        case .shared, .requested, .invited, .replied, .askedUpdate, .declined: true
        case .allowedFuture, .revoked: false
        }
    }
}

/// A group this phone shares free/busy with without asking each time.
public struct AgentOpening: Equatable, Sendable {
    public let slot: DateInterval
    public let free: Int
    public let total: Int
}

public struct AgentGrant: Codable, Identifiable, Equatable, Sendable {
    public var group: String
    public var groupName: String
    public var since: Date
    public var id: String { group }
}

/// A request a standing grant answered by itself, kept to count each member's requests in a day.
struct StandingAnswer: Codable, Equatable {
    var request: String
    var from: String
    var date: Date

    /// Past this, a standing grant waits for a tap, so nobody can walk through a whole year.
    static let furthest: TimeInterval = 60 * 86_400
    static let perDay = 3
}

/// An invite as its author sent it, for this phone until the private message is read back.
struct SentInvite: Codable, Equatable {
    var start: Date
    var title: String?
    var minutes: Int?

    func apply(to job: inout AgentJob?) {
        job?.invited = start
        if let title { job?.inviteTitle = title }
        if let minutes { job?.inviteMinutes = minutes }
    }
}

/// Grants and activity, kept on this phone only.
struct AgentLocalStore {
    let defaults: UserDefaults?
    let account: String

    private var grantsKey: String { "groups.agents.grants.\(account)" }
    private var activityKey: String { "groups.agents.activity.\(account)" }
    private var askKey: String { "groups.agents.askOn.\(account)" }
    private var privateRepliesKey: String { "groups.agents.privateReplies.\(account)" }
    private var privateInvitesKey: String { "groups.agents.privateInvites.\(account)" }
    private var pendingDocRequestsKey: String { "groups.agents.pendingDocRequests.\(account)" }
    private var inviteTimestampsKey: String { "groups.inviteTimestamps.\(account)" }
    static let activityLimit = 200

    func inviteTimestamps() -> [String: [String: Date]] {
        guard let data = defaults?.data(forKey: inviteTimestampsKey),
              let raw = try? JSONDecoder().decode([String: [String: Date]].self, from: data) else { return [:] }
        return raw
    }

    func saveInviteTimestamps(_ map: [String: [String: Date]]) {
        defaults?.set(try? JSONEncoder().encode(map), forKey: inviteTimestampsKey)
    }

    func privateReplies() -> [UUID: String] {
        guard let data = defaults?.data(forKey: privateRepliesKey),
              let raw = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return Dictionary(uniqueKeysWithValues: raw.compactMap { k, v in UUID(uuidString: k).map { ($0, v) } })
    }

    func savePrivateReplies(_ replies: [UUID: String]) {
        let raw = Dictionary(uniqueKeysWithValues: replies.map { ($0.key.uuidString, $0.value) })
        defaults?.set(try? JSONEncoder().encode(raw), forKey: privateRepliesKey)
    }

    func privateInvites() -> [UUID: SentInvite] {
        guard let data = defaults?.data(forKey: privateInvitesKey) else { return [:] }
        // Before edited invites were kept, only the start was saved.
        guard let raw = (try? JSONDecoder().decode([String: SentInvite].self, from: data))
                ?? (try? JSONDecoder().decode([String: Date].self, from: data))?.mapValues({ SentInvite(start: $0) }) else { return [:] }
        return Dictionary(uniqueKeysWithValues: raw.compactMap { k, v in UUID(uuidString: k).map { ($0, v) } })
    }

    func savePrivateInvites(_ invites: [UUID: SentInvite]) {
        let raw = Dictionary(uniqueKeysWithValues: invites.map { ($0.key.uuidString, $0.value) })
        defaults?.set(try? JSONEncoder().encode(raw), forKey: privateInvitesKey)
    }

    func pendingDocRequests() -> Set<String> {
        Set(defaults?.stringArray(forKey: pendingDocRequestsKey) ?? [])
    }

    func savePendingDocRequests(_ rooms: Set<String>) {
        defaults?.set(Array(rooms).sorted(), forKey: pendingDocRequestsKey)
    }

    /// Keyed by this account, then by the doc's room.
    func declinedDocRequests() -> [String: GroupDocAccessDecline] {
        guard let data = defaults?.data(forKey: "groups.docDeclines.\(account)") else { return [:] }
        return (try? JSONDecoder().decode([String: GroupDocAccessDecline].self, from: data)) ?? [:]
    }

    func openedDocDates() -> [String: Date] {
        defaults?.dictionary(forKey: "groups.docOpened.\(account)") as? [String: Date] ?? [:]
    }

    /// What older builds left in plain settings.
    func removeDocNotes() {
        defaults?.removeObject(forKey: "groups.docDeclines.\(account)")
        defaults?.removeObject(forKey: "groups.docOpened.\(account)")
    }

    private var availabilityKey: String { "groups.availability.\(account)" }

    func availability() -> [String: AvailabilitySharing] {
        guard let data = defaults?.data(forKey: availabilityKey) else { return [:] }
        return (try? JSONDecoder().decode([String: AvailabilitySharing].self, from: data)) ?? [:]
    }

    func saveAvailability(_ sharing: [String: AvailabilitySharing]) {
        defaults?.set(try? JSONEncoder().encode(sharing), forKey: availabilityKey)
    }

    private var owedKey: String { "\(availabilityKey).owed" }

    func availabilityOwed() -> Set<String> { Set(defaults?.stringArray(forKey: owedKey) ?? []) }

    func saveAvailabilityOwed(_ rooms: Set<String>) { defaults?.set(Array(rooms), forKey: owedKey) }

    func grants() -> [AgentGrant] {
        guard let data = defaults?.data(forKey: grantsKey) else { return [] }
        return (try? JSONDecoder().decode([AgentGrant].self, from: data)) ?? []
    }

    func saveGrants(_ grants: [AgentGrant]) {
        defaults?.set(try? JSONEncoder().encode(grants), forKey: grantsKey)
    }

    private var standingKey: String { "groups.agents.standing.\(account)" }

    func standingAnswers() -> [StandingAnswer] {
        guard let data = defaults?.data(forKey: standingKey) else { return [] }
        return (try? JSONDecoder().decode([StandingAnswer].self, from: data)) ?? []
    }

    func saveStandingAnswers(_ answers: [StandingAnswer]) {
        defaults?.set(try? JSONEncoder().encode(answers), forKey: standingKey)
    }

    func activity() -> [AgentActivity] {
        guard let data = defaults?.data(forKey: activityKey) else { return [] }
        return (try? JSONDecoder().decode([AgentActivity].self, from: data)) ?? []
    }

    func saveActivity(_ entries: [AgentActivity]) {
        defaults?.set(try? JSONEncoder().encode(Array(entries.prefix(Self.activityLimit))), forKey: activityKey)
    }

    func askOn() -> Set<String> { Set(defaults?.stringArray(forKey: askKey) ?? []) }

    func setAskOn(_ rooms: Set<String>) { defaults?.set(Array(rooms).sorted(), forKey: askKey) }
}
