import Foundation
import Observation
import TotalityCore

/// Shared lists and projects (step 6). Each lives in its own end-to-end encrypted room, which the app
/// hands over as `SharedRooms`; nothing of a shared list is kept anywhere else. A list that isn't shared
/// stays in the person's own sealed storage until they share it.
@MainActor
@Observable
public final class SharedListsModel {
    public enum Phase: Equatable {
        case idle, loading, ready
        case unavailable(String)
    }

    public private(set) var phase = Phase.idle
    @ObservationIgnored var roomsChanged: (@MainActor () -> Void)?
    public private(set) var lists: [SharedListState] = [] {
        didSet { if lists.map(\.room) != oldValue.map(\.room) { roomsChanged?() } }
    }
    public private(set) var invites: [SharedRoomInvite] = []
    public private(set) var own: String?
    /// Names and photos of people in your lists, from their public profiles.
    public private(set) var profiles: [String: PublicProfile] = [:]
    public var notice: String?
    public var requestedLinkedRoom: String?

    @ObservationIgnored private let rooms: (any SharedRooms)?
    @ObservationIgnored public var directory: (any ProfileDirectory)?
    @ObservationIgnored private let clock: @Sendable () -> Date
    @ObservationIgnored private var refreshing = false
    /// Asked to refresh while already refreshing: it goes round once more.
    @ObservationIgnored private var refreshAgain = false
    /// How often this device has asked for a copy in each room. A phone nobody can answer stops asking.
    @ObservationIgnored private var asked: [String: Int] = [:]
    private static let askLimit = 3
    /// Counts reads, so one that began earlier never replaces what a later one showed.
    @ObservationIgnored private var readCount = 0
    @ObservationIgnored private var shownRead: [String: Int] = [:]
    /// Rooms with posts from others still to read.
    @ObservationIgnored private var changed: Set<String> = []
    @ObservationIgnored private var catchingUp: Task<Void, Never>?

    public init(rooms: (any SharedRooms)?, now: @escaping @Sendable () -> Date = { Date() }) {
        self.rooms = rooms
        clock = now
    }

    public var isAvailable: Bool {
        if case .unavailable = phase { return false }
        return rooms != nil
    }

    public func list(_ room: String) -> SharedListState? {
        lists.first { $0.room == room }
    }

    /// Open tasks given to you in every shared list, with the list each is from.
    public var assignedToMe: [(list: SharedListState, task: SharedTask)] {
        guard let own else { return [] }
        return lists.flatMap { list in list.assigned(to: own).map { (list, $0) } }
    }

    /// What to call someone: "You", their profile name, or their handle.
    public func name(of username: String) -> String {
        if username == own { return "You" }
        return profiles[username]?.name ?? username
    }

    /// First name only, for short lines like "From Jonah".
    public func shortName(of username: String) -> String {
        if username == own { return "You" }
        return name(of: username).split(separator: " ").first.map(String.init) ?? username
    }

    public func photo(of username: String) -> Data? {
        profiles[username]?.photo
    }

    // MARK: Loading

    public func linkedCard(_ link: SharedRoomLink, opening: Bool = false) async throws -> SharedRoomCard {
        guard link.kind == .list, let rooms else { throw SharedRoomError.notAllowed }
        let history: SharedRoomHistory
        let member: SharedRoomMember
        do {
            (history, member) = try await rooms.historyForLinkedItem(in: link.room)
        } catch SharedRoomError.notAllowed {
            forget(link.room)
            throw SharedRoomError.notAllowed
        }
        let state = SharedListState.build(room: link.room, history: history)
        guard !state.isClosed, state.list == nil || state.list?.id == link.item else { throw SharedRoomError.notAllowed }
        guard state.list != nil else { throw SharedRoomError.failed("The shared list hasn’t arrived yet.") }
        if opening {
            own = member.username
            _ = mayShow(startRead(), of: link.room)
            if let index = lists.firstIndex(where: { $0.room == link.room }) { lists[index] = state }
            else { lists.append(state) }
        }
        let live = state.liveTasks
        let done = live.filter(\.task.isCompleted).count
        return SharedRoomCard(title: state.displayName, status: "\(done) of \(live.count) items done")
    }

    /// Reads invites and every shared list's room again.
    public func refresh() async {
        if refreshing {
            refreshAgain = true
            return
        }
        repeat {
            refreshAgain = false
            await readAll()
        } while refreshAgain
    }

    private func readAll() async {
        guard let rooms else { return }
        if let reason = rooms.unavailableReason {
            phase = .unavailable(reason)
            return
        }
        refreshing = true
        defer { refreshing = false }
        if phase == .idle { phase = .loading }
        let now = await rooms.ownUsername
        if now != own {
            // Someone else is signed in to Messages now, so the last account's lists and invites go.
            lists = []
            invites = []
            profiles = [:]
            asked = [:]
            changed = []
            shownRead = [:]
            notice = nil
        }
        own = now
        do {
            invites = try await rooms.invites()
            var loaded: [(state: SharedListState, read: Int)] = []
            let started = readCount
            for room in try await rooms.rooms() {
                do {
                    let began = startRead()
                    let state = try await read(room, rooms: rooms)
                    if state.isClosed {
                        // The owner deleted it for everyone, so it leaves this person's Tasks too.
                        try? await rooms.leave(room)
                        continue
                    }
                    loaded.append((state, began))
                } catch SharedRoomError.notAllowed {
                    forget(room)
                } catch SharedRoomError.notEncrypted {
                    // Never shown: the label says end-to-end encrypted, so a room that isn't is left.
                    try? await rooms.leave(room)
                }
            }
            // A list read again while the others loaded stays as it is, and one left meanwhile stays gone.
            var shown = loaded.compactMap { mayShow($0.read, of: $0.state.room) ? $0.state : list($0.state.room) }
            // One made or accepted meanwhile wasn't in the rooms this started from.
            let known = Set(shown.map(\.room))
            let added = lists.filter { shownRead[$0.room, default: 0] > started && !known.contains($0.room) }
            shown += added
            lists = shown.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
            phase = .ready
            await loadProfiles()
        } catch let error as SharedRoomError {
            if case .unavailable(let reason) = error { phase = .unavailable(reason) } else { show(error) }
        } catch {
            if error.isStop {
                if phase == .loading { phase = .idle }
                return
            }
            notice = "Shared lists couldn't be read. Pull down to try again."
            if phase == .loading { phase = .ready }
        }
    }

    private func loadProfiles() async {
        guard let directory else { return }
        var people = Set(lists.flatMap { $0.members.map(\.username) })
        people.formUnion(invites.compactMap(\.inviter))
        if let own { people.remove(own) }
        guard !people.isEmpty, let found = try? await directory.profiles(of: Array(people).sorted(), photos: [:]) else { return }
        profiles.merge(found) { _, new in new }
    }

    private func startRead() -> Int {
        readCount += 1
        return readCount
    }

    /// Whether a read that began as number `read` may be shown: not when a later one already is.
    private func mayShow(_ read: Int, of room: String) -> Bool {
        guard shownRead[room, default: 0] <= read else { return false }
        shownRead[room] = read
        return true
    }

    private func forget(_ room: String) {
        shownRead[room] = .max
        lists.removeAll { $0.room == room }
    }

    /// Reads a room, then answers or makes an ask for the list if someone still can't open its first posts.
    private func read(_ room: String, rooms: any SharedRooms) async throws -> SharedListState {
        let state = SharedListState.build(room: room, history: try await rooms.history(of: room))
        guard !state.isClosed, let own else { return state }
        if state.isComplete, !state.hasGap {
            asked[room] = nil
            guard state.member(own)?.role.canEdit == true, !state.waitingForCopy.subtracting([own]).isEmpty else { return state }
            guard (try? await sendCopy(of: state, rooms: rooms)) != nil else { return state }
        } else {
            guard state.hasGap, state.members.contains(where: { $0.username != own && !$0.isInvited }),
                  !state.waitingForCopy.contains(own), asked[room, default: 0] < Self.askLimit else { return state }
            asked[room, default: 0] += 1
            do {
                try await rooms.post(try SharedPost(kind: .askForCopy).encoded(), to: room)
            } catch {
                asked[room, default: 1] -= 1
                return state
            }
        }
        return SharedListState.build(room: room, history: try await rooms.history(of: room))
    }

    /// Matrix gives someone asked in later the room's key only from the next post on, never the earlier
    /// ones, so the whole list goes again for them.
    private func sendCopy(of state: SharedListState, rooms: any SharedRooms) async throws {
        for post in try state.snapshotPosts() { try await rooms.post(post, to: state.room) }
    }

    /// Someone posted in a shared room: if it's one of these lists, it's read again shortly, once for a
    /// burst of posts.
    public func posted(in room: String) {
        guard phase == .ready, list(room) != nil else { return }
        changed.insert(room)
        guard catchingUp == nil else { return }
        catchingUp = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            await self?.catchUp()
        }
    }

    private func catchUp() async {
        let account = own
        while let room = changed.popFirst(), own == account {
            let began = startRead()
            guard let rooms, let state = try? await read(room, rooms: rooms), own == account, mayShow(began, of: room),
                  let index = lists.firstIndex(where: { $0.room == room }) else { continue }
            if state.isClosed {
                try? await rooms.leave(room)
                forget(room)
            } else {
                lists[index] = state
            }
        }
        catchingUp = nil
    }

    private func reload(_ room: String) async {
        guard let rooms else { return }
        do {
            let began = startRead()
            let state = try await read(room, rooms: rooms)
            guard mayShow(began, of: room) else { return }
            guard !state.isClosed, let own, state.member(own)?.isInvited == false else { forget(room); return }
            if let index = lists.firstIndex(where: { $0.room == room }) { lists[index] = state } else { lists.append(state) }
        } catch let error as SharedRoomError {
            if error == .notAllowed || error == .notEncrypted { forget(room) }
            show(error)
        } catch {
            if !error.isStop { notice = "That list couldn't be read. Pull down to try again." }
        }
    }

    private func show(_ error: any Error) {
        if error.isStop { return }
        notice = (error as? SharedRoomError)?.message ?? "That didn't go through. Try again."
    }

    /// Runs a change, then reads the room again so the screen shows what everyone now sees.
    @discardableResult
    private func perform(_ room: String?, _ work: @MainActor (any SharedRooms) async throws -> Void) async -> Bool {
        guard let rooms else { return false }
        do {
            try await work(rooms)
            if let room { await reload(room) }
            return true
        } catch {
            show(error)
            return false
        }
    }

    // MARK: Sharing and invites

    /// Shares a project or an area with no projects in it: makes its room, posts the list and its tasks,
    /// then invites each person. Returns the room, after which the caller removes the private copy.
    public func share(_ list: TaskList, tasks: [TaskItem], with people: [String: SharedRole]) async -> String? {
        guard let rooms else { return nil }
        guard list.kind != .smart else {
            notice = "Smart lists can't be shared. Share a project or an area instead."
            return nil
        }
        let invitees = people.filter { $0.key != own && $0.value != .owner }
        do {
            // Nobody is invited until everything is in, so no one joins a half-made list. They can't open what
            // came before their invitation, so the list goes once more after it.
            let room = try await rooms.create(inviting: [:])
            var shared = list
            shared.areaID = nil
            shared.isPinned = false
            try await rooms.post(try SharedPost(kind: .list, list: shared).encoded(), to: room)
            for task in tasks where task.listID == list.id {
                var copy = task
                copy.reminders = []
                copy.nagging = nil
                copy.snoozedUntil = nil
                try await rooms.post(try SharedPost(kind: .task, task: copy).encoded(), to: room)
            }
            for (person, role) in invitees.sorted(by: { $0.key < $1.key }) {
                try await rooms.invite(person, as: role, to: room)
            }
            await reload(room)
            if !invitees.isEmpty, let state = self.list(room), state.isComplete { try? await sendCopy(of: state, rooms: rooms) }
            return room
        } catch {
            show(error)
            return nil
        }
    }

    public func invite(_ username: String, as role: SharedRole, to room: String) async -> Bool {
        let handle = Self.handle(username)
        guard !handle.isEmpty, handle != own, isOwner(room) else { return false }
        return await perform(room) { rooms in
            try await rooms.invite(handle, as: role, to: room)
            if let state = self.list(room), state.isComplete { try? await self.sendCopy(of: state, rooms: rooms) }
        }
    }

    public func accept(_ invite: SharedRoomInvite) async {
        shownRead[invite.room] = nil
        guard await perform(invite.room, { try await $0.accept(invite.room) }) else { return }
        invites.removeAll { $0.room == invite.room }
    }

    /// Quiet: the person who invited you isn't told (owner decision, 2026-11-18).
    public func decline(_ invite: SharedRoomInvite) async {
        guard await perform(nil, { try await $0.decline(invite.room) }) else { return }
        invites.removeAll { $0.room == invite.room }
    }

    public func setRole(_ role: SharedRole, for username: String, in room: String) async {
        guard isOwner(room), username != own else { return }
        await perform(room) { try await $0.setRole(role, for: username, in: room) }
    }

    /// They stop getting changes. What they already saw stays on their devices: that's how end-to-end
    /// encryption works, and the confirmation says so.
    public func remove(_ username: String, from room: String) async {
        guard isOwner(room), username != own else { return }
        await perform(room) { try await $0.remove(username, from: room) }
    }

    /// Leaves a list. The owner must hand it over first, so a list is never left without one.
    public func leave(_ room: String) async -> Bool {
        let others = list(room)?.members.filter { !$0.isInvited && $0.username != own } ?? []
        // Whoever made the list stays an owner after handing it over, so what counts is whether another is there.
        if isOwner(room), !others.isEmpty, !others.contains(where: { $0.role == .owner }) {
            notice = "Make someone who can edit the owner first, or delete the list for everyone."
            return false
        }
        guard await perform(nil, { try await $0.leave(room) }) else { return false }
        forget(room)
        return true
    }

    /// Makes `username` the owner and you an editor, then leaves.
    public func handOverAndLeave(_ room: String, to username: String) async -> Bool {
        guard isOwner(room), let list = list(room), list.member(username)?.role.canEdit == true else {
            notice = "Only someone who can edit can become the owner."
            return false
        }
        // The server has taken the new owner by the time this returns, whether or not this phone has heard back.
        guard await perform(nil, { rooms in
            try await rooms.setRole(.owner, for: username, in: room)
            try await rooms.leave(room)
        }) else { return false }
        forget(room)
        return true
    }

    /// Owner only: everyone's copy goes, then the room is emptied and left.
    public func deleteForEveryone(_ room: String) async -> Bool {
        guard let list = list(room), list.owner?.username == own else {
            notice = SharedRoomError.notAllowed.message
            return false
        }
        let done = await perform(nil) { rooms in
            try await rooms.post(try SharedPost(kind: .closeList).encoded(), to: room)
            for member in list.members where member.username != self.own {
                try? await rooms.remove(member.username, from: room)
            }
            try await rooms.leave(room)
        }
        if done { forget(room) }
        return done
    }

    public func chatPartners() async -> [String] {
        await rooms?.chatPartners() ?? []
    }

    // MARK: Tasks in a shared list

    private func myRole(in room: String) -> SharedRole? {
        guard let own else { return nil }
        return list(room)?.member(own)?.role
    }

    public func canEdit(_ room: String) -> Bool {
        myRole(in: room)?.canEdit == true
    }

    public func isOwner(_ room: String) -> Bool {
        myRole(in: room) == .owner
    }

    @discardableResult
    private func send(_ post: SharedPost, to room: String) async -> Bool {
        guard let own, let current = list(room), current.isEncrypted, !current.isClosed,
              current.member(own)?.isInvited == false else { return false }
        guard canEdit(room) || post.kind == .comment else {
            notice = "You can view this list. Ask its owner if you'd like to edit it."
            return false
        }
        #if DEBUG
        if rooms == nil, let index = lists.firstIndex(where: { $0.room == room }) {
            return lists[index].apply(post, id: UUID().uuidString, sender: own, date: clock())
        }
        #endif
        return await perform(room) { try await $0.post(try post.encoded(), to: room) }
    }

    @discardableResult
    public func add(_ title: String, to room: String, heading: UUID? = nil) async -> Bool {
        guard let post = list(room)?.addPost(title, heading: heading, at: clock()) else { return false }
        return await send(post, to: room)
    }

    /// Puts one of this person's own tasks into the list. Reminders, snoozes and links are private, so
    /// they stay off it.
    @discardableResult
    func adopt(_ task: TaskItem, into room: String) async -> Bool {
        guard let list = list(room)?.list else { return false }
        var copy = task
        copy.listID = list.id
        copy.headingID = nil
        if copy.place == .inbox { copy.place = .anytime }
        copy.reminders = []
        copy.nagging = nil
        copy.snoozedUntil = nil
        copy.repeatRule = nil
        if !copy.isAvailableToAsk { copy.cameFromCalendar = true }
        copy.source = nil
        copy.links = []
        return await send(SharedPost(kind: .task, task: copy), to: room)
    }

    /// Changes a task's parts and posts it whole; the edit times make it merge with anyone else's change.
    @discardableResult
    public func change(_ taskID: UUID, in room: String, _ edit: (inout TaskItem) -> Void) async -> Bool {
        guard let state = list(room), state.tasks[taskID] != nil else { return false }
        guard let post = state.changePost(taskID, at: clock(), edit) else { return true }
        return await send(post, to: room)
    }

    public func rename(_ room: String, to name: String) async {
        guard let post = list(room)?.renamePost(name, at: clock()) else { return }
        await send(post, to: room)
    }

    public func move(_ taskID: UUID, onto target: UUID, in room: String) async {
        for post in list(room)?.movePosts(taskID, onto: target, at: clock()) ?? [] {
            guard await send(post, to: room) else { return }
        }
    }

    /// Ticks it off, or back on, for everyone in the list.
    public func toggle(_ taskID: UUID, in room: String) async {
        let now = clock()
        await change(taskID, in: room) { $0.completedAt = $0.isCompleted ? nil : now }
    }

    public func remove(task taskID: UUID, from room: String) async {
        await send(SharedPost(kind: .removeTask, taskID: taskID), to: room)
    }

    /// Gives a task to someone who can edit, or to nobody. `messageThem` also posts a line in your chat with
    /// them, which is off unless chosen because it sends a message.
    public func assign(_ taskID: UUID, in room: String, to username: String?, messageThem: Bool = false) async {
        guard let state = list(room), let shared = state.tasks[taskID], !shared.removed else { return }
        if let username, state.member(username)?.role.canEdit != true {
            notice = "Only people who can edit can be given a task."
            return
        }
        guard let post = state.assignPost(taskID, to: username, at: clock()),
              await send(post, to: room), messageThem, let username, username != own, let rooms else { return }
        do {
            try await rooms.message("I gave you “\(shared.task.displayTitle)” in \(state.displayName), in Tasks.", to: username)
        } catch {
            notice = "The task is assigned, but the chat message didn't go."
        }
    }

    /// Anyone in the list can comment, viewers included.
    @discardableResult
    public func comment(_ text: String, on taskID: UUID, in room: String) async -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard trimmed.count <= SharedPost.commentLimit else {
            notice = "That comment is too long. Keep it under \(SharedPost.commentLimit) characters."
            return false
        }
        return await send(SharedPost(kind: .comment, taskID: taskID, text: trimmed), to: room)
    }

    /// A handle as typed, with any @ and spaces taken off, lowercased.
    public static func handle(_ typed: String) -> String {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while text.hasPrefix("@") { text.removeFirst() }
        if let colon = text.firstIndex(of: ":") { text = String(text[..<colon]) }
        return text
    }
}

#if DEBUG
extension SharedListsModel {
    static func sampleLists(now: Date, calendar: Calendar) -> SharedListsModel {
        let model = SharedListsModel(rooms: nil)
        model.own = "me"
        model.phase = .ready
        let members = [SharedRoomMember(username: "me", role: .owner),
                       SharedRoomMember(username: "Dana", role: .editor),
                       SharedRoomMember(username: "Sam", role: .editor)]
        let history = SharedRoomHistory(events: [.roles(["me": 100, "Dana": 50, "Sam": 50])],
                                        members: members, isEncrypted: true)
        func make(_ name: String, rows: [(String, String)]) -> SharedListState {
            var state = SharedListState.build(room: "sample-" + name, history: history)
            let start = now.addingTimeInterval(-3600)
            let list = TaskList(name: name, kind: .project, createdAt: start)
            _ = state.apply(SharedPost(kind: .list, list: list), id: "list", sender: "me", date: start)
            for (i, row) in rows.enumerated() {
                let due = row.1 == "Sam" ? TaskDay(now, in: calendar).adding(days: 1, in: calendar) : nil
                let task = TaskItem(title: row.0, place: .anytime, when: due, listID: list.id, order: Double(i),
                                    createdAt: start, completedAt: i == 2 ? start : nil)
                let post = SharedPost(kind: .task, task: task, assignment: .init(username: row.1, at: start))
                _ = state.apply(post, id: "row-\(i)", sender: "Dana", date: start)
                if row.1 == "Sam" {
                    _ = state.apply(SharedPost(kind: .comment, taskID: task.id, text: "I’ll take the stove"),
                                    id: "comment", sender: "Sam", date: start)
                }
            }
            return state
        }
        model.lists = [make("Packing", rows: [("Stove and one canister", "Sam"), ("Bear can", "Dana"), ("Map and compass", "me")]),
                       make("Uintas trip", rows: [("Book the lot", "me")])]
        return model
    }
}
#endif
