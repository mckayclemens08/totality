import Foundation
import TotalityCore

/// A private link to one group doc: the group's room, the doc's room and, in a folder, which file, nothing else. It carries no title,
/// key or invitation, so it opens only for someone already in the group, and the doc itself only for someone
/// the doc lets in.
public struct GroupDocLink: Hashable, Sendable, Identifiable {
    public static let host = "groupdoc"
    public let group: String
    public let doc: String
    /// Which file of a doc that's a whole folder.
    public let file: UUID?

    public init?(group: String, doc: String, file: UUID? = nil) {
        guard GroupNames.isRoomID(group), GroupNames.isRoomID(doc), group != doc else { return nil }
        self.group = group
        self.doc = doc
        self.file = file
    }

    public init?(_ url: URL) {
        guard url.scheme == "totality", url.host == Self.host, url.path.isEmpty || url.path == "/",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems, (2...3).contains(items.count),
              let group = items.first(where: { $0.name == "group" })?.value,
              let doc = items.first(where: { $0.name == "doc" })?.value else { return nil }
        let file = items.first { $0.name == "file" }?.value.flatMap(UUID.init(uuidString:))
        guard items.count == 2 || file != nil else { return nil }
        self.init(group: group, doc: doc, file: file)
    }

    /// Two files of one folder are two different places.
    public var id: String { group + " " + doc + (file.map { " " + $0.uuidString } ?? "") }

    public var url: URL {
        var parts = URLComponents()
        parts.scheme = "totality"
        parts.host = Self.host
        parts.queryItems = [URLQueryItem(name: "group", value: group), URLQueryItem(name: "doc", value: doc)]
        if let file { parts.queryItems?.append(URLQueryItem(name: "file", value: file.uuidString.lowercased())) }
        return parts.url!
    }
}

/// An encrypted post in the group room asking for, or answering a request for, access to one doc.
/// It names only the doc's room, never its title. Requests count only from current group members; answers
/// only from someone at Admin or above when they sent it.
struct GroupDocAccessPost: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case docAccessRequest, docAccessAnswer }

    var v = 1
    var kind: Kind
    var id: UUID
    var room: String
    var level: GroupDocAccess?
    /// For answers: who asked, and whether they were let in.
    var requester: String?
    var approved: Bool?

    static func request(_ room: String, level: GroupDocAccess = .view) -> Self {
        Self(kind: .docAccessRequest, id: UUID(), room: room, level: level)
    }

    static func answer(_ request: GroupDocAccessRequest, approved: Bool) -> Self {
        Self(kind: .docAccessAnswer, id: request.id, room: request.room, requester: request.username.lowercased(), approved: approved)
    }

    func encoded() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }

    static func decode(_ body: String) -> Self? {
        guard body.utf8.count <= 4_096, let post = try? JSONDecoder().decode(Self.self, from: Data(body.utf8)),
              post.v == 1, GroupNames.isRoomID(post.room) else { return nil }
        switch post.kind {
        case .docAccessRequest:
            // Links ask for view access only; anything more is given from the Access screen.
            guard post.level == .view, post.requester == nil, post.approved == nil else { return nil }
        case .docAccessAnswer:
            guard post.requester.map({ !GroupsModel.handle($0).isEmpty }) == true, post.approved != nil else { return nil }
        }
        return post
    }
}

/// Someone in the group asking a doc's managers to let them in.
public struct GroupDocAccessRequest: Hashable, Sendable, Identifiable {
    public let id: UUID
    public let room: String
    public let username: String
    public let level: GroupDocAccess
    public let date: Date
}

/// What a private link shows.
public enum GroupDocLinkState: Equatable, Sendable {
    case checking
    /// The doc opens for this account.
    case canOpen(GroupDoc)
    case noAccess
    case pending
    /// A manager said no. It stays said.
    case declined(GroupDocAccessDecline)
    case failed(String)
}

/// Who turned a request for one doc down, and when.
public struct GroupDocAccessDecline: Codable, Equatable, Sendable {
    public let by: String
    public let date: Date
}

/// A request of this account's own that didn't let them in (yet). It names no title: the doc can't be read.
public struct GroupDocOwnRequest: Equatable, Sendable, Identifiable {
    public let room: String
    public let asked: Date?
    public let declined: GroupDocAccessDecline?
    public var id: String { room }
}

/// Requests read from a group room's history.
struct GroupDocAccessLedger {
    /// Open requests: the latest from each person for each doc, not yet answered.
    var open: [GroupDocAccessRequest] = []
    /// Docs this account has an open request for.
    var ownPending: Set<String> = []
    /// Docs where this account's latest request was approved.
    var ownApproved: Set<String> = []
    var ownResolved: Set<String> = []
    /// Docs where this account's latest request was turned down.
    var ownDeclined: [String: GroupDocAccessDecline] = [:]
    var ownAsked: [String: Date] = [:]
    /// The answer to this account's latest request for each doc.
    var ownAnswers: [(room: String, approved: Bool, by: String, date: Date)] = []

    /// Only the latest 500 posts are decoded, so a flood can't slow every phone in the group. An answer
    /// counts only if it names the request's doc and person, comes from Admin or above, and, where `managers`
    /// knows the doc's managers, from one of them.
    static func reading(
        _ history: SharedRoomHistory, own: String?, members: Set<String>, managers: [String: Set<String>] = [:],
        privateEvents: [SharedRoomEvent] = []
    ) -> Self {
        guard history.isEncrypted else { return Self() }
        let firstDecoded = max(0, history.events.count - 500)
        var levels: [String: Int] = [:]
        var latest: [String: GroupDocAccessRequest] = [:]
        var answers: [GroupDocAccessRequest: (approved: Bool, by: String, date: Date)] = [:]
        let privatePosts = privateEvents.filter { if case .post = $0 { true } else { false } }
        for (index, event) in (history.events + privatePosts).enumerated() {
            switch event {
            case .roles(let now):
                let opening = index == 0 ? history.groupOpening(now) : now
                levels = Dictionary(opening.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: max)
            case .post(_, let sender, let date, let body):
                guard index >= firstDecoded, let post = GroupDocAccessPost.decode(body) else { continue }
                let who = sender.lowercased()
                switch post.kind {
                case .docAccessRequest:
                    guard members.contains(who), let level = post.level else { continue }
                    let key = who + "\n" + post.room
                    if let previous = latest[key], previous.date > date { continue }
                    latest[key] = GroupDocAccessRequest(id: post.id, room: post.room, username: sender, level: level, date: date)
                case .docAccessAnswer:
                    let level = index < history.events.count ? levels[who] : history.members.first {
                        !$0.isInvited && $0.username.lowercased() == who
                    }?.level
                    guard (level ?? 0) >= GroupRole.manageLevel,
                          let requester = post.requester?.lowercased(),
                          let request = latest[requester + "\n" + post.room], request.id == post.id,
                          managers[post.room].map({ $0.contains(who) }) ?? true else { continue }
                    answers[request] = (post.approved == true, sender, date)
                }
            case .unreadable:
                continue
            }
        }
        var ledger = Self()
        ledger.open = latest.values
            .filter { answers[$0] == nil }
            .sorted { $0.date < $1.date }
        if let own = own?.lowercased() {
            let mine = latest.values.filter { $0.username.lowercased() == own }
            ledger.ownPending = Set(mine.filter { answers[$0] == nil }.map(\.room))
            ledger.ownResolved = Set(mine.filter { answers[$0] != nil }.map(\.room))
            ledger.ownApproved = Set(mine.filter { answers[$0]?.approved == true }.map(\.room))
            for request in mine {
                if let answer = answers[request] {
                    ledger.ownAnswers.append((request.room, answer.approved, answer.by, answer.date))
                    if !answer.approved { ledger.ownDeclined[request.room] = GroupDocAccessDecline(by: answer.by, date: answer.date) }
                } else {
                    ledger.ownAsked[request.room] = request.date
                }
            }
        }
        return ledger
    }
}

extension GroupsModel {
    // MARK: - Links

    /// A copyable link to a doc. It works only for people in the group whom the doc lets in.
    public func link(to doc: GroupDoc, file: UUID? = nil, in group: Group) -> URL? {
        GroupDocLink(group: group.room, doc: doc.room, file: file)?.url
    }

    /// Opens a private doc link in a group this account already belongs to. Returns the group's room.
    /// Groups load first if they haven't yet, so a link tapped at launch still opens.
    public func openDocLink(_ url: URL) async -> String? {
        guard var link = GroupDocLink(url) else { return nil }
        if group(link.group) == nil { await load() }
        // A link from before the group was handed over opens the doc that follows.
        link = GroupDocLink(group: latestRoom(link.group), doc: latestRoom(link.doc), file: link.file) ?? link
        guard let group = group(link.group), ownRole(in: group) != nil,
              group.docs.contains(where: { $0.room == link.doc && !$0.pool && $0.docKind?.isCompanion != true }) else { return nil }
        linkedDoc = link
        openingFile = link
        return group.room
    }

    private func accessLedger(_ history: SharedRoomHistory, group: Group, own: String?, members: Set<String>) async -> GroupDocAccessLedger {
        let events = await rooms.privateEvents(in: group)
        let managers = group.owner.map { [$0.lowercased()] } ?? []
        let allowed = Dictionary(group.docs.map { ($0.room, Set(managers)) }, uniquingKeysWith: { first, _ in first })
        let ledger = GroupDocAccessLedger.reading(history, own: own, members: members, managers: allowed, privateEvents: events)
        if !ledger.ownResolved.isEmpty {
            localPendingDocRequests.subtract(ledger.ownResolved)
            agentStore.savePendingDocRequests(agentStore.pendingDocRequests().subtracting(ledger.ownResolved))
        }
        // A no is kept on this phone, so it holds when the message that said it can't be read again.
        var declined = docDeclines
        let openedSince = agentStore.openedDocDates()
        for (room, decline) in ledger.ownDeclined where decline.date > openedSince[room] ?? .distantPast {
            declined[room] = decline
        }
        for room in ledger.ownApproved { declined[room] = nil }
        keep(declined)
        return ledger
    }

    private var docDeclines: [String: GroupDocAccessDecline] {
        agentStore.declinedDocRequests().merging(localDocDeclines) { _, now in now }
    }

    private func keep(_ declines: [String: GroupDocAccessDecline]) {
        localDocDeclines = declines
        agentStore.saveDeclinedDocRequests(declines)
    }

    /// Forgets a no once the doc has opened, so being taken off it later doesn't bring the old answer back.
    private func forgetDecline(_ room: String) {
        var declined = docDeclines
        declined[room] = nil
        keep(declined)
        var opened = agentStore.openedDocDates()
        opened[room] = .now
        agentStore.saveOpenedDocDates(opened)
    }

    /// What this account asked for and hasn't been let into, for the Docs list. Approvers' docs keep
    /// their titles to themselves.
    public func ownDocRequests(in shown: Group) async -> [GroupDocOwnRequest] {
        guard ownRole(in: shown) != nil,
              let history = try? await rooms.historyForAccessCheck(of: shown.room),
              let live = readGroup(history, room: shown.room) else { return [] }
        let own = await rooms.ownUsername
        let members = Set(history.members.filter { !$0.isInvited }.map { $0.username.lowercased() })
        let ledger = await accessLedger(history, group: live, own: own, members: members)
        let declined = docDeclines
        let pending = localPendingDocRequests.union(agentStore.pendingDocRequests()).union(ledger.ownPending)
        return live.docs.compactMap { doc in
            guard !doc.pool, doc.docKind?.isCompanion != true, rooms.membership(in: doc.room) != .joined else { return nil }
            let no = ledger.ownPending.contains(doc.room) ? nil : declined[doc.room]
            guard no != nil || pending.contains(doc.room) else { return nil }
            return GroupDocOwnRequest(room: doc.room, asked: ledger.ownAsked[doc.room], declined: no)
        }
    }

    /// The answers this account has had, a no only while it still stands.
    func ownDocAnswers(in shown: Group) async -> [(room: String, approved: Bool, by: String, date: Date)] {
        guard ownRole(in: shown) != nil,
              let history = try? await rooms.historyForAccessCheck(of: shown.room),
              let live = readGroup(history, room: shown.room) else { return [] }
        let own = await rooms.ownUsername
        let members = Set(history.members.filter { !$0.isInvited }.map { $0.username.lowercased() })
        let ledger = await accessLedger(history, group: live, own: own, members: members)
        return ledger.ownAnswers.filter { answer in live.docs.contains { $0.room == answer.room && !$0.pool } }
    }

    public func docLinkState(_ link: GroupDocLink) async -> GroupDocLinkState {
        guard let shown = group(link.group) else { return .noAccess }
        do {
            let history = try await rooms.historyForAccessCheck(of: shown.room)
            guard let live = readGroup(history, room: shown.room),
                  let doc = live.docs.first(where: { $0.room == link.doc && !$0.pool && $0.docKind?.isCompanion != true }) else { return .noAccess }
            let own = await rooms.ownUsername
            let members = Set(history.members.filter { !$0.isInvited }.map { $0.username.lowercased() })
            let ledger = await accessLedger(history, group: live, own: own, members: members)
            // An approved request leaves an invite; the usual load accepts it after checking who sent it.
            if rooms.membership(in: doc.room) == .invited, ledger.ownApproved.contains(doc.room) {
                await load()
                if rooms.membership(in: doc.room) != .joined {
                    return .failed("Your access was approved, but the doc couldn’t be joined. Try again.")
                }
            }
            if rooms.membership(in: doc.room) == .joined {
                do {
                    _ = try await openDocState(doc, in: live)
                    forgetDecline(doc.room)
                    localPendingDocRequests.remove(doc.room)
                    agentStore.savePendingDocRequests(agentStore.pendingDocRequests().subtracting([doc.room]))
                    return .canOpen(doc)
                } catch SharedRoomError.notAllowed {
                    // Fall through: in the room but without access counts as no access.
                }
            }
            if ledger.ownPending.contains(doc.room) { return .pending }
            if let decline = docDeclines[doc.room] { return .declined(decline) }
            if localPendingDocRequests.contains(doc.room)
                || agentStore.pendingDocRequests().contains(doc.room) { return .pending }
            return .noAccess
        } catch {
            return .failed(Self.describe(error))
        }
    }

    /// Asks the doc's managers for view access. The post names the doc's room and the level, never a title.
    @discardableResult
    public func requestDocAccess(_ link: GroupDocLink) async -> Bool {
        guard !closed, let shown = group(link.group), ownRole(in: shown) != nil else {
            notice = "You’re not in this group any more."
            return false
        }
        do {
            let history = try await rooms.historyForAccessCheck(of: shown.room)
            guard let live = readGroup(history, room: shown.room),
                  live.docs.contains(where: { $0.room == link.doc && !$0.pool && $0.docKind?.isCompanion != true }) else {
                notice = "This doc isn’t in the group any more."
                return false
            }
            let own = await rooms.ownUsername
            let members = Set(history.members.filter { !$0.isInvited }.map { $0.username.lowercased() })
            let ledger = await accessLedger(history, group: live, own: own, members: members)
            if ledger.ownPending.contains(link.doc)
                || localPendingDocRequests.contains(link.doc)
                || agentStore.pendingDocRequests().contains(link.doc) {
                return true
            }
            // Asked once and told no: the answer stands.
            guard docDeclines[link.doc] == nil else { return false }
            guard let owner = live.owner, let own, members.contains(own.lowercased()), owner.lowercased() != own.lowercased(),
                  live.docs.contains(where: { $0.room == link.doc && $0.restricted && !$0.pool && $0.docKind?.isCompanion != true }) else {
                notice = "Couldn’t find an owner to send this request to."
                return false
            }
            // Decision A1 (X3): send restricted doc access requests privately in an encrypted Messages chat,
            // never to the whole group room. Never include a doc title.
            let body = "Access request (\(live.name)): view access to a restricted doc\n\(link.url.absoluteString)"
            let request = try GroupDocAccessPost.request(link.doc).encoded()
            try await rooms.sendPrivateMessage(PrivatePost.body(body, group: live.room, post: request), to: [owner], title: nil)
            localPendingDocRequests.insert(link.doc)
            agentStore.savePendingDocRequests(localPendingDocRequests.union(agentStore.pendingDocRequests()))
            return true
        } catch {
            notice = Self.describe(error)
            return false
        }
    }

    // MARK: - Answering

    /// Open requests for one doc, for the people who manage it. Requests from someone who already has
    /// access, or who left the group, are left out.
    public func accessRequests(for snapshot: GroupDocAccessSnapshot, in shown: Group) async throws -> [GroupDocAccessRequest] {
        #if DEBUG
        if debugDocs { return [] }
        #endif
        let history = try await rooms.historyForAccessCheck(of: shown.room)
        let members = Set(history.members.filter { !$0.isInvited }.map { $0.username.lowercased() })
        let inDoc = try await rooms.freshMembers(of: snapshot.doc.room)
        let hasAccess = Set(inDoc.filter { !$0.isInvited }.map { $0.username.lowercased() })
        let managers = Set(inDoc.filter { !$0.isInvited && $0.level >= GroupRole.manageLevel }.map { $0.username.lowercased() })
        guard let own = await rooms.ownUsername, managers.contains(own.lowercased()),
              let live = readGroup(history, room: shown.room), live.role(of: own)?.manages == true,
              live.docs.contains(where: { $0.room == snapshot.doc.room && !$0.pool }) else { return [] }
        let events = await rooms.privateEvents(in: live)
        return GroupDocAccessLedger.reading(history, own: nil, members: members, managers: [snapshot.doc.room: managers],
                                            privateEvents: events).open.filter {
            $0.room == snapshot.doc.room && !hasAccess.contains($0.username.lowercased())
        }
    }

    /// Lets someone in at the level they asked for, or turns them down. Approving goes through the same
    /// checked path as the Access screen; the answer is posted only after access is saved.
    @discardableResult
    public func answer(_ request: GroupDocAccessRequest, approve: Bool, snapshot: GroupDocAccessSnapshot, in group: Group) async -> Bool {
        guard request.room == snapshot.doc.room,
              let pending = try? await accessRequests(for: snapshot, in: group),
              pending.contains(where: { $0.id == request.id && $0.username == request.username }) else {
            notice = "This request is no longer available."
            return false
        }
        if approve {
            guard let member = snapshot.roster.first(where: { $0.username.lowercased() == request.username.lowercased() }),
                  snapshot.canChange(member.role) else {
                notice = "@\(request.username) isn’t in \(group.name) any more."
                return false
            }
            guard await saveDocAccess(snapshot.setting(.view, for: member), for: snapshot, in: self.group(group.room) ?? group) else {
                return false
            }
        }
        do {
            let answer = try GroupDocAccessPost.answer(request, approved: approve).encoded()
            let decision = approve ? "Access approved" : "Access declined"
            try await rooms.sendPrivateMessage(PrivatePost.body(decision, group: group.room, post: answer), to: [request.username], title: nil)
            return true
        } catch {
            notice = Self.describe(error)
            return false
        }
    }

    /// Open requests across the group for docs whose access this account can change, newest last.
    public func reviewableRequests(in shown: Group) async -> [GroupDocAccessRequest] {
        guard let own = await rooms.ownUsername, ownRole(in: shown)?.manages == true,
              let history = try? await rooms.historyForAccessCheck(of: shown.room) else { return [] }
        let members = Set(history.members.filter { !$0.isInvited }.map { $0.username.lowercased() })
        guard let live = readGroup(history, room: shown.room), live.role(of: own)?.manages == true else { return [] }
        let events = await rooms.privateEvents(in: live)
        let open = GroupDocAccessLedger.reading(history, own: nil, members: members, privateEvents: events).open
            .filter { request in live.docs.contains { $0.room == request.room && !$0.pool && $0.docKind?.isCompanion != true } }
        var result: [GroupDocAccessRequest] = []
        var managed: [String: Set<String>?] = [:]
        for request in open {
            if managed[request.room] == nil {
                guard rooms.membership(in: request.room) == .joined,
                      let inDoc = try? await rooms.freshMembers(of: request.room),
                      inDoc.contains(where: { !$0.isInvited && $0.username.lowercased() == own.lowercased() && $0.level >= GroupRole.owner.rawValue }) else {
                    managed[request.room] = .some(nil)
                    continue
                }
                managed[request.room] = Set(inDoc.filter { !$0.isInvited }.map { $0.username.lowercased() })
            }
            guard let entry = managed[request.room], let joined = entry,
                  !joined.contains(request.username.lowercased()) else { continue }
            result.append(request)
        }
        return result
    }
}
