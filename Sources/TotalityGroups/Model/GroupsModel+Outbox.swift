import Foundation
import TotalityCore

/// A forum topic, reply or calendar answer approved with a tap while offline, sealed on this phone until it has
/// gone. Its ID is made before the first try, and `attempted` is written down before anything leaves, so it is
/// never sent twice. Managing, inviting, roles, deleting, leaving, pinning, tags and event edits never wait.
struct WaitingGroupPost: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable { case topic, reply, rsvp }

    var id = UUID()
    var kind: Kind
    /// The group's room, its name, and who approved it.
    var group: String
    var place: String
    var author: String
    var date = Date()
    var attempted = false
    /// A topic's title, or the event an answer is for.
    var title = ""
    var tags: [String] = []
    var body = ""
    /// The topic replied to, or the event answered.
    var target: UUID?
    var parent: UUID?
    var answer: RSVP?

    var forumPost: ForumPost {
        kind == .topic ? ForumPost(kind: .topic, id: id, title: title, tags: tags, body: body)
            : ForumPost(kind: .reply, id: id, topic: target, parent: parent, body: body)
    }

    func encoded() throws -> String {
        kind == .rsvp ? try CalendarPost(kind: .rsvp, id: id, event: target, answer: answer).encoded()
            : try forumPost.encoded()
    }
}

/// Words that were refused or cancelled, kept until they're posted or thrown away. A reply names its topic.
struct GroupDraft: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var group: String
    var topic: UUID?
    var title = ""
    var tags: [String] = []
    var body: String
}

struct GroupsOutboxFile: Codable, Sendable {
    static let key = "groups.outbox"
    var account: String
    var items: [WaitingGroupPost]
    var drafts: [GroupDraft]
}

/// The room says no: not now and not later.
private struct Refused: Error {
    var reason: String
    var topicGone = false
}
/// Nothing can be said yet, as while a group hasn't loaded.
private struct NotYet: Error {}

extension GroupsModel {
    func mustWait(_ group: Group) -> Bool { snapshotStore != nil && (isNetworkDown() || isSaved(group)) }

    /// Whether to offer writing a topic, reply or answer. A saved copy only lets it wait: nothing is sent until the
    /// room has said this person may.
    func canWrite(_ kind: ChannelKind, in group: Group) -> Bool {
        guard isSaved(group) else { return (ownRole(in: group) ?? .guest) >= .member && canPost(to: kind, in: group) }
        guard snapshotStore != nil, let saved = savedGroups[group.room], saved.ownRole >= .member else { return false }
        return saved.channels.contains { $0.kind == kind }
    }

    // MARK: Showing

    func isWaitingPost(_ id: UUID) -> Bool { waiting.contains { $0.id == id } }

    func isWaitingAnswer(_ event: UUID, in group: Group) -> Bool {
        waiting.contains { $0.kind == .rsvp && $0.target == event && $0.group == group.room }
    }

    /// The forum with what hasn't gone yet.
    func withWaiting(_ forum: Forum?, in group: Group) -> Forum? {
        let posts = waiting.filter { $0.group == group.room && $0.kind != .rsvp }
        guard !posts.isEmpty else { return forum }
        var shown = forum ?? Forum()
        for item in posts {
            var post = Forum.Item(id: item.id, author: item.author, date: item.date, body: item.body)
            if item.kind == .topic {
                (post.title, post.tags) = (item.title, item.tags)
            } else {
                (post.topic, post.parent) = (item.target, item.parent)
            }
            shown.addWaiting(post)
        }
        return shown
    }

    /// The answer to light: the one still waiting, or the one the group has.
    func myAnswer(to item: GroupCalendar.Item, in group: Group) -> RSVP? {
        waiting.last { $0.kind == .rsvp && $0.target == item.id && $0.group == group.room }?.answer
            ?? item.answers[ownUsername ?? ""]
    }

    /// Your latest answer shows even before it has gone.
    func applyWaiting(to calendar: GroupCalendar?, of group: Group) -> GroupCalendar? {
        var calendar = calendar
        for item in waiting where item.kind == .rsvp && item.group == group.room {
            if let event = item.target, let answer = item.answer {
                calendar?.answerWaiting(event, answer, as: item.author)
            }
        }
        return calendar
    }

    // MARK: Keeping

    func adopt(_ file: GroupsOutboxFile?) {
        guard !closed, let file, file.account == inviteAccountID?.uuidString else { return }
        waiting = file.items
        returnedDrafts = file.drafts
    }

    /// One write at a time, in order, of the list as it is now.
    private func writeWaiting() async throws {
        guard let store = snapshotStore, let account = inviteAccountID?.uuidString else {
            throw SharedRoomError.failed("Couldn’t save that to send later.")
        }
        let file = GroupsOutboxFile(account: account, items: waiting, drafts: returnedDrafts)
        let earlier = writingWaiting
        let task = Task {
            _ = await earlier?.result
            try await store.save(file, key: GroupsOutboxFile.key)
        }
        writingWaiting = task
        try await task.value
    }

    func eraseWaiting(from store: SavedSnapshotStore) {
        let writing = writingWaiting
        waiting = []
        returnedDrafts = []
        writingWaiting = nil
        Task {
            _ = await writing?.result
            await store.remove(key: GroupsOutboxFile.key)
        }
    }

    // MARK: Queueing

    /// A new topic or reply the person tapped to post. True when it's waiting on this phone instead of sent.
    @discardableResult
    func submit(_ post: ForumPost, in shown: Group) async throws -> Bool {
        guard post.kind == .topic || post.kind == .reply, let id = post.id else {
            try await send(post, in: shown)
            return false
        }
        var item = WaitingGroupPost(id: id, kind: post.kind == .topic ? .topic : .reply, group: shown.room,
                                    place: shown.name, author: "")
        (item.title, item.tags, item.body) = (post.title ?? "", post.tags ?? [], post.body ?? "")
        (item.target, item.parent) = (post.topic, post.parent)
        // A reply to a topic still waiting goes after it.
        if !mustWait(shown) && !(post.topic.map(isWaitingPost) ?? false) {
            do {
                try await send(post, in: shown)
                return false
            } catch let error as SharedRoomError where snapshotStore != nil && Self.isConnectionLoss(error) {
                item.attempted = error == .deliveryUnknown
            }
        }
        _ = try item.encoded()
        try await queue(item, needing: .forum, in: shown)
        return true
    }

    /// A calendar answer. A later one replaces an earlier one still waiting.
    @discardableResult
    func answerEvent(_ answer: RSVP, to event: UUID, in shown: Group) async throws -> Bool {
        let post = CalendarPost(kind: .rsvp, event: event, answer: answer)
        var item = WaitingGroupPost(kind: .rsvp, group: shown.room, place: shown.name, author: "")
        (item.target, item.answer) = (event, answer)
        item.title = shownCalendar(of: shown)?.items[event]?.post.title ?? "Event"
        if !mustWait(shown) && !isWaitingAnswer(event, in: shown) {
            do {
                try await send(post, in: shown)
                return false
            } catch let error as SharedRoomError where snapshotStore != nil && Self.isConnectionLoss(error) {
                item.attempted = error == .deliveryUnknown
            }
        }
        try await queue(item, needing: .calendar, in: shown)
        if !mustWait(shown) { await drainWaiting() }
        return true
    }

    private static func isConnectionLoss(_ error: SharedRoomError) -> Bool {
        if case .unavailable = error { return true }
        return error == .deliveryUnknown
    }

    private func queue(_ item: WaitingGroupPost, needing kind: ChannelKind, in shown: Group) async throws {
        await restoreSaved()
        // Judged by what's on screen. It's asked again of the room before anything goes.
        guard !closed, isSaved(shown) ? canWrite(kind, in: shown) : canWrite(kind, in: group(shown.room) ?? shown) else {
            throw SharedRoomError.notAllowed
        }
        var item = item
        item.author = ownUsername ?? ""
        if item.author.isEmpty { item.author = await rooms.ownUsername ?? "" }
        // The same words in the same place, still waiting, are one post.
        if item.kind != .rsvp, waiting.contains(where: {
            $0.kind == item.kind && $0.group == item.group && $0.target == item.target && $0.parent == item.parent
                && $0.title == item.title && $0.body == item.body
        }) { return }
        let before = waiting
        if item.kind == .rsvp {
            waiting.removeAll { $0.kind == .rsvp && $0.group == item.group && $0.target == item.target && $0.id != sendingWaiting }
        }
        waiting.append(item)
        do {
            try await writeWaiting()
        } catch {
            waiting = before
            throw SharedRoomError.failed("Couldn’t save that to send later.")
        }
    }

    // MARK: Words handed back

    /// Words that couldn't be sent to a group this person has since left. No screen of that group can hand them back.
    public var strandedDraft: StrandedDraft? {
        guard phase == .ready, !isIncomplete else { return nil }
        return returnedDrafts.first {
            group($0.group) == nil && !unresolvedRooms.contains($0.group) && rooms.membership(in: $0.group) == .left
        }.map { StrandedDraft(id: $0.id, text: [$0.title, $0.body].filter { !$0.isEmpty }.joined(separator: "\n")) }
    }

    func returnedDraft(in group: Group, topic: UUID?) -> GroupDraft? {
        returnedDrafts.first { $0.group == group.room && $0.topic == topic }
    }

    /// It was posted or thrown away.
    public func dropDraft(_ id: UUID) async {
        guard returnedDrafts.contains(where: { $0.id == id }) else { return }
        returnedDrafts.removeAll { $0.id == id }
        try? await writeWaiting()
    }

    /// Takes it out of the queue and keeps its words.
    private func takeBack(_ item: WaitingGroupPost, topicGone: Bool = false) async {
        waiting.removeAll { $0.id == item.id }
        switch item.kind {
        case .rsvp: break
        case .topic:
            returnedDrafts.append(GroupDraft(group: item.group, title: item.title, tags: item.tags, body: item.body))
        case .reply:
            // With its topic gone there is no reply box to put it in, so it's kept as a new topic's words.
            let topic = topicGone ? nil : item.target
            if let index = returnedDrafts.firstIndex(where: { $0.group == item.group && $0.topic == topic }) {
                returnedDrafts[index].body += "\n" + item.body
            } else {
                returnedDrafts.append(GroupDraft(group: item.group, topic: topic, body: item.body))
            }
        }
        forumRevision += 1
        try? await writeWaiting()
    }

    // MARK: Sending

    /// Sends what's waiting, oldest first, one at a time, after asking the room again whether it's still allowed.
    public func drainWaiting() async {
        await restoreSaved()
        guard !closed, !drainingWaiting, !waiting.isEmpty, !isNetworkDown(), rooms.unavailableReason == nil else { return }
        drainingWaiting = true
        defer { drainingWaiting = false }
        _ = await refresh(checking: nil)
        // Only ever as the person who approved it.
        guard !closed, phase == .ready, let who = await rooms.ownUsername else { return }
        var tried: Set<UUID> = []
        var sent = false
        while !closed, !isNetworkDown(), var item = waiting.first(where: { !tried.contains($0.id) }) {
            tried.insert(item.id)
            guard item.author.isEmpty || item.author == who else { continue }
            sendingWaiting = item.id
            defer { sendingWaiting = nil }
            do {
                let (channel, history) = try await checkAccess(item, as: who)
                guard !closed, waiting.contains(where: { $0.id == item.id }) else { continue }
                if !Self.went(item, by: who, in: history) {
                    try checkTarget(item, in: history, group: channel.group)
                    // A lost answer, and a history that can't show whether it arrived: never a second try.
                    if item.attempted, !Self.covers(history, item, by: who) {
                        throw Refused(reason: "Couldn’t check whether that was sent, so it’s kept here.")
                    }
                    item.attempted = true
                    if let index = waiting.firstIndex(where: { $0.id == item.id }) { waiting[index] = item }
                    // Written down before anything leaves. A phone that can't write it sends nothing.
                    try await writeWaiting()
                    guard !closed else { return }
                    try await rooms.post(item.encoded(), to: channel.room)
                }
                guard !closed else { return }
                waiting.removeAll { $0.id == item.id }
                // If this can't be written, the next try finds it already there.
                try? await writeWaiting()
                sent = true
                forumRevision += 1
            } catch let error as SharedRoomError where Self.isConnectionLoss(error) {
                return
            } catch {
                let refusal: Refused? = switch error {
                case let refused as Refused: refused
                case SharedRoomError.notAllowed: Refused(reason: "You can’t post in \(item.place) any more.")
                default: nil
                }
                guard let refusal, !closed else { continue }
                await takeBack(item, topicGone: refusal.topicGone)
                notice = refusal.reason
            }
        }
        if sent, !closed { _ = await refresh(checking: nil) }
    }

    /// Membership and the right to post in that channel, read from the rooms now.
    private func checkAccess(_ item: WaitingGroupPost, as who: String) async throws
        -> (channel: (room: String, group: Group), history: SharedRoomHistory) {
        let gone = Refused(reason: "You can’t post in \(item.place) any more.")
        let room = latestRoom(item.group)
        if rooms.membership(in: room) == .left { throw gone }
        guard group(room) != nil else {
            if unresolvedRooms.contains(room) || rooms.membership(in: room) == .joined { throw NotYet() }
            throw gone
        }
        guard !stale.contains(room),
              let now = readGroup(try await rooms.historyForAccessCheck(of: room), room: room) else { throw NotYet() }
        guard !waitsForCopy(now) else { throw NotYet() }
        guard let role = now.role(of: who), role >= .member else { throw gone }
        let kind: ChannelKind = item.kind == .rsvp ? .calendar : .forum
        guard let channel = now.channels.first(where: { $0.kind == kind }), canPost(in: channel, of: now),
              rooms.membership(in: channel.room) != .left else { throw gone }
        guard channels(of: now).contains(where: { $0.room == channel.room }) else { throw NotYet() }
        let history = try await rooms.historyForAccessCheck(of: channel.room)
        guard history.isEncrypted else { throw NotYet() }
        guard history.members.contains(where: { $0.username == who && !$0.isInvited }) else { throw gone }
        return ((channel.room, now), history)
    }

    private static func went(_ item: WaitingGroupPost, by who: String, in history: SharedRoomHistory) -> Bool {
        history.events.contains { event in
            guard case .post(_, let sender, _, let body) = event, sender == who else { return false }
            return item.kind == .rsvp ? CalendarPost.decode(body)?.id == item.id : ForumPost.decode(body)?.id == item.id
        }
    }

    /// Whether the history reaches back to when this was written, with nothing of yours unreadable since.
    private static func covers(_ history: SharedRoomHistory, _ item: WaitingGroupPost, by who: String) -> Bool {
        let since = item.date.addingTimeInterval(-120)
        var reaches = history.reachedStart
        for event in history.events {
            switch event {
            case .post(_, _, let date, _): if date < since { reaches = true }
            case .unreadable(_, let sender, let date): if sender == who && date >= since { return false }
            case .roles: break
            }
        }
        return reaches
    }

    private func checkTarget(_ item: WaitingGroupPost, in history: SharedRoomHistory, group: Group) throws {
        switch item.kind {
        case .topic: break
        case .reply:
            let forum = Forum.reading(history: history, group: group)
            guard let id = item.target, let topic = forum.items[id] else {
                if item.target.map(isWaitingPost) ?? false { throw NotYet() }
                throw Refused(reason: "Your reply wasn’t added: the topic was removed.", topicGone: true)
            }
            if topic.lockedBy != nil { throw Refused(reason: "Your reply wasn’t added: the topic is locked.") }
            if let parent = item.parent, forum.items[parent]?.topic != id {
                throw Refused(reason: "Your reply wasn’t added: the reply you responded to was removed.")
            }
        case .rsvp:
            let calendar = GroupCalendar.reading(history)
            guard let id = item.target, calendar.items[id]?.post.askAnswers == true else {
                throw Refused(reason: "Your answer wasn’t sent: \(item.title) isn’t asking any more.")
            }
        }
    }
}

extension GroupsModel: OutboxSource {
    public var outboxItems: [OutboxItem] {
        waiting.map { item in
            let (title, what) = switch item.kind {
            case .topic: (item.title, "Topic")
            case .reply: (item.body, "Reply")
            case .rsvp: ("\(item.answer?.rawValue.capitalized ?? ""): \(item.title)", "Answer")
            }
            return OutboxItem(id: item.id.uuidString, module: .groups, title: String(title.prefix(80)),
                              detail: "Groups · " + what, state: .waiting, canCancel: item.id != sendingWaiting,
                              place: item.place, keepsDraft: item.kind != .rsvp)
        }
    }

    public func retryOutbox(_ id: String) async { await drainWaiting() }

    public func cancelOutbox(_ id: String) async {
        guard let id = UUID(uuidString: id), id != sendingWaiting, let item = waiting.first(where: { $0.id == id }) else { return }
        await takeBack(item)
    }

    public func reviewOutbox(_ id: String) -> Bool { false }
}

public struct StrandedDraft: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let text: String
}
