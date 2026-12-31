import Foundation
import Observation
import TotalityCore

/// Docs shared with other Totality users (issue 228). Each lives in its own end-to-end encrypted room,
/// which the app hands over as `SharedRooms`, so the Reader never imports Messages. Nothing of a shared
/// doc is kept anywhere else: every device builds it from the room.
@MainActor
@Observable
public final class SharedDocsModel {
    public enum Phase: Equatable {
        case idle, loading, ready
        case unavailable(String)
    }

    public private(set) var phase = Phase.idle
    @ObservationIgnored var roomsChanged: (@MainActor () -> Void)?
    public private(set) var docs: [SharedDocState] = [] {
        didSet {
            let now = docs.map(\.room)
            guard now != oldValue.map(\.room) else { return }
            // A doc this person left, lost or signed out of takes its opened photos with it.
            photoCache = photoCache.filter { now.contains($0.key) }
            roomsChanged?()
        }
    }
    /// How many posts have arrived in each shared doc's room, so an open doc reads them at once.
    public private(set) var arrivals: [String: Int] = [:]
    public private(set) var invites: [SharedRoomInvite] = []
    public private(set) var own: String?
    public private(set) var profiles: [String: PublicProfile] = [:]
    public var notice: String?
    public var requestedLinkedRoom: String?

    @ObservationIgnored private let rooms: (any SharedRooms)?
    @ObservationIgnored public var directory: (any ProfileDirectory)?
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var lastRefresh: ContinuousClock.Instant?
    /// How often this device has asked for each room's doc while it still can't read it. A part of the answer
    /// can be lost, so it asks more than once, but not for ever.
    @ObservationIgnored private var asked: [String: Int] = [:]
    private static let askLimit = 3
    /// Docs created on this device, seeded locally so the sharer never depends on reading their own
    /// initial posts back from the room.
    @ObservationIgnored private var seeded: [String: SharedDocState] = [:]
    /// Photos opened on this device, by room. In memory only.
    @ObservationIgnored var photoCache: [String: [UUID: NotePhoto]] = [:]
    @ObservationIgnored var photoRooms: (any SharedRooms)? { rooms }
    /// Docs whose missing photos the person has been told about, before leaving or stopping goes ahead without them.
    @ObservationIgnored var toldOfMissingPhotos: Set<String> = []
    /// Used when polling non-seeded reloads if tests want zero pause.
    @ObservationIgnored public var confirmPause = Duration.milliseconds(500)
    @ObservationIgnored public var confirmAttempts = 20

    public init(rooms: (any SharedRooms)?) {
        self.rooms = rooms
    }

    public var isAvailable: Bool {
        if case .unavailable = phase { return false }
        return rooms != nil
    }

    public func doc(_ room: String) -> SharedDocState? {
        docs.first { $0.room == room }
    }

    /// False once this person was removed from a doc, even before the list is read again.
    public func isStillIn(_ room: String) -> Bool {
        guard doc(room) != nil else { return false }
        guard let own, let rooms else { return true }
        return rooms.localMembership(in: room, for: own) != false
    }

    public func name(of username: String) -> String {
        if username == own { return "You" }
        return profiles[username]?.name ?? username
    }

    public func photo(of username: String) -> Data? {
        profiles[username]?.photo
    }

    private func role(in room: String) -> SharedRole? {
        guard let own else { return nil }
        return doc(room)?.member(own)?.role
    }

    public func canEdit(_ room: String) -> Bool { role(in: room)?.canEdit == true }

    public func hasOtherMembers(_ doc: SharedDocState) -> Bool {
        doc.members.contains { $0.username != own }
    }

    /// The line under a doc in the Shared list: who else it's with, then whose it is. "With Carter Nielson ·
    /// You're the owner", or "With Carter Nielson · Owner: Carter · You can edit".
    public func detail(of doc: SharedDocState) -> String {
        let everyone = doc.members.filter { $0.username != own }
        // Once someone has joined, an invitation still waiting isn't someone it's shared with yet.
        let here = everyone.filter { !$0.isInvited }
        let others = (here.isEmpty ? everyone : here).map { firstName(of: $0.username) }
        if !doc.isComplete, others.isEmpty {
            return "Just you · Can't open on this device"
        }
        guard !others.isEmpty else { return "Just you" }
        if others.count > 3 { return "You, \(others.prefix(3).joined(separator: ", ")) and \(others.count - 3) more" }
        let all = ["You"] + others
        return "\(all.dropLast().joined(separator: ", ")) and \(all[all.count - 1])"
    }

    /// This person's own doc as words to copy elsewhere, read from the room now. Nil when the room can't say, or it
    /// isn't theirs. Photos stay behind: their keys belong to this room.
    func freshOwnText(_ room: String) async -> GroupDocText? {
        guard let rooms, let own, let history = try? await rooms.history(of: room) else { return nil }
        let state = SharedDocState.build(room: room, history: history, seed: seeded[room])
        guard state.isComplete, !state.isClosed, state.member(own)?.role == .owner else { return nil }
        let words = state.text.components(separatedBy: "\n").filter { PhotoReferences.ids(in: $0).isEmpty }
        return GroupDocText(title: state.displayTitle, text: words.joined(separator: "\n"))
    }

    /// "Carter", from a profile's name, or the handle when there's no profile.
    public func firstName(of username: String) -> String {
        let full = name(of: username)
        guard profiles[username] != nil, let first = full.split(separator: " ").first else { return full }
        return String(first)
    }

    public func isOwner(_ room: String) -> Bool { role(in: room) == .owner }

    // MARK: Loading

    public func linkedCard(_ link: SharedRoomLink, opening: Bool = false) async throws -> SharedRoomCard {
        guard link.kind == .doc, let rooms else { throw SharedRoomError.notAllowed }
        let (history, member) = try await rooms.historyForLinkedItem(in: link.room)
        let doc = SharedDocState.build(room: link.room, history: history, seed: own == member.username ? seeded[link.room] : nil)
        guard !doc.isClosed, doc.docID == nil || doc.docID == link.item else { throw SharedRoomError.notAllowed }
        guard doc.isComplete, doc.docID == link.item else {
            throw SharedRoomError.failed("The shared doc hasn’t arrived yet.")
        }
        if opening {
            own = member.username
            if let index = docs.firstIndex(where: { $0.room == link.room }) { docs[index] = doc }
            else { docs.append(doc) }
        }
        let words = String(doc.visibleBlocks.prefix(2).map(\.text).joined(separator: "\n").prefix(350))
        let excerpt = String(MarkdownText.plainText(words).prefix(160))
        let count = history.members.filter { !$0.isInvited }.count
        let status = "\(member.role.canEdit ? "Can edit" : "Can view") · \(count) \(count == 1 ? "person" : "people")"
        return SharedRoomCard(title: doc.displayTitle, excerpt: excerpt.isEmpty ? nil : excerpt, status: status)
    }

    /// The refresh nobody asked for, on the app's beat: no more often than the Reader's interval.
    public func refreshIfDue(now: ContinuousClock.Instant = .now) async {
        guard AppRefresh.isDue(last: lastRefresh, now: now, every: AppRefresh.interval(for: .reader)) else { return }
        await refresh()
        if phase == .ready { lastRefresh = now }
    }

    public func refresh() async {
        guard let rooms, !refreshing else { return }
        if let reason = rooms.unavailableReason {
            phase = .unavailable(reason)
            return
        }
        refreshing = true
        defer { refreshing = false }
        if phase == .idle { phase = .loading }
        let now = await rooms.ownUsername
        if now != own {
            // Someone else is signed in to Messages now, so the last account's docs go.
            docs = []
            invites = []
            profiles = [:]
            asked = [:]
            seeded = [:]
            notice = nil
        }
        own = now
        do {
            invites = try await rooms.invites()
            var loaded: [SharedDocState] = []
            for room in try await rooms.rooms() {
                do {
                    let state = try await read(room, rooms: rooms)
                    if state.isClosed {
                        try? await rooms.leave(room)
                        continue
                    }
                    loaded.append(state)
                } catch SharedRoomError.notEncrypted {
                    // Never shown: the label says end-to-end encrypted, so a room that isn't is left.
                    try? await rooms.leave(room)
                }
            }
            docs = loaded.sorted { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
            phase = .ready
            await loadProfiles()
        } catch where error.isStop {
            if phase == .loading { phase = .idle }
        } catch let error as SharedRoomError {
            if case .unavailable(let reason) = error { phase = .unavailable(reason) } else { show(error) }
        } catch {
            notice = "Shared docs couldn't be read. Pull down to try again."
            if phase == .loading { phase = .ready }
        }
    }

    /// Reads a room, then answers or makes an ask for the doc if a late joiner still needs it.
    private func read(_ room: String, rooms: any SharedRooms) async throws -> SharedDocState {
        var state = SharedDocState.build(room: room, history: try await rooms.history(of: room), seed: seeded[room])
        guard !state.isClosed, let own else { return state }
        let mine = state.member(own)?.role
        if state.isComplete, mine?.canEdit == true, !state.waitingForCopy.subtracting([own]).isEmpty {
            // Someone joined after the doc was written and can't open its first posts. Send them the doc.
            if (try? await sendSnapshot(of: state, rooms: rooms)) == true {
                state = SharedDocState.build(room: room, history: try await rooms.history(of: room), seed: seeded[room])
            }
        } else if !state.isComplete, hasOtherMembers(state), !state.waitingForCopy.contains(own), asked[room, default: 0] < Self.askLimit {
            asked[room, default: 0] += 1
            if (try? await rooms.post(try SharedDocPost(kind: .askForCopy).encoded(), to: room)) != nil {
                state = SharedDocState.build(room: room, history: try await rooms.history(of: room), seed: seeded[room])
            } else {
                asked[room, default: 1] -= 1
            }
        }
        if state.isComplete { asked[room] = nil }
        return state
    }

    private func sendSnapshot(of state: SharedDocState, rooms: any SharedRooms) async throws -> Bool {
        guard let id = state.docID else { return false }
        return try await sendSnapshot(docID: id, title: state.title, titleRev: state.titleRev, blocks: state.visibleBlocks, photos: state.shownPhotos, to: state.room, rooms: rooms)
    }

    /// The whole doc as one post or more. Matrix hands someone invited later the room's key only from the
    /// next post on, never the earlier ones, so this is what lets them read it without waiting for an answer.
    private func sendSnapshot(
        docID: UUID, title: String, titleRev: Int, blocks: [SharedBlock], photos: [SharedDocPhoto], to room: String, rooms: any SharedRooms
    ) async throws -> Bool {
        let first = SharedDocPost(kind: .snapshot, docID: docID, title: title, titleRev: titleRev)
        guard let posts = try SharedDocPost.chunked(blocks, first: first, rest: .snapshot) else { return false }
        // First, so they're known by the time the words that show them arrive.
        for post in try SharedDocPhoto.posts(photos, docID: docID) { try await rooms.post(try post.encoded(), to: room) }
        for post in posts { try await rooms.post(post, to: room) }
        return true
    }

    /// Updates `seeded[room]` (if this device originated the doc) and `docs` with a locally posted event.
    private func applyLocally(_ post: SharedDocPost, room: String, sender: String) {
        let now = Date()
        if var seed = seeded[room] {
            _ = seed.apply(post, sender: sender, date: now)
            seeded[room] = seed
        }
        if let index = docs.firstIndex(where: { $0.room == room }) {
            var current = docs[index]
            if current.apply(post, sender: sender, date: now) {
                docs[index] = current
            }
        }
    }

    /// Reads one doc again, for the open screen.
    /// A post arrived in a shared room, any kind of one. Only an open doc reads it now; the rest wait their turn.
    public func posted(in room: String) {
        guard docs.contains(where: { $0.room == room }) else { return }
        arrivals[room, default: 0] += 1
    }

    public func reload(_ room: String) async {
        guard let rooms else { return }
        if own == nil { own = await rooms.ownUsername }
        do {
            let state = try await read(room, rooms: rooms)
            if state.isClosed {
                try? await rooms.leave(room)
                seeded[room] = nil
                docs.removeAll { $0.room == room }
                return
            }
            if let index = docs.firstIndex(where: { $0.room == room }) { docs[index] = state } else { docs.append(state) }
        } catch let error as SharedRoomError {
            if error == .notAllowed {
                // Removed from it: it goes from this person's Reader.
                seeded[room] = nil
                docs.removeAll { $0.room == room }
            }
            show(error)
        } catch {
            if !error.isStop { notice = "That doc couldn't be read. Pull down to try again." }
        }
    }

    private func loadProfiles() async {
        guard let directory else { return }
        var people = Set(docs.flatMap { $0.members.map(\.username) })
        people.formUnion(invites.compactMap(\.inviter))
        if let own { people.remove(own) }
        guard !people.isEmpty, let found = try? await directory.profiles(of: Array(people).sorted(), photos: [:]) else { return }
        profiles.merge(found) { _, new in new }
    }

    private func show(_ error: any Error) {
        if error.isStop { return }
        if let error = error as? SharedRoomError {
            notice = switch error {
            case .notEncrypted: "That doc isn't end-to-end encrypted, so the Reader won't open it."
            case .notAllowed: "Only the doc's owner can do that."
            default: error.message
            }
        } else {
            notice = "That didn't go through. Try again."
        }
    }

    @discardableResult
    private func perform(_ room: String?, _ work: @MainActor (any SharedRooms) async throws -> Void) async -> Bool {
        guard let rooms else { return false }
        if own == nil { own = await rooms.ownUsername }
        do {
            try await work(rooms)
            if let room { await reload(room) }
            return true
        } catch {
            show(error)
            return false
        }
    }

    // MARK: Sharing

    /// Makes the doc's room with all invitees, posts the doc, and immediately seeds live collaborative
    /// state locally so the sharer's device never waits on or depends on reading its own posts back.
    public func share(title: String, text: String, with people: [String: SharedRole]) async -> String? {
        await share(title: title, text: text, photos: [], with: people)
    }

    /// `photos` are the note's own. Only those its words still show go.
    func share(title: String, text: String, photos: [NotePhoto], with people: [String: SharedRole]) async -> String? {
        guard let rooms else { return nil }
        if own == nil { own = await rooms.ownUsername }
        let docID = UUID()
        let trimmedTitle = String(title.prefix(SharedDocPost.titleLimit))
        let blocks = DocBlocks.split(text).enumerated().map { SharedBlock(order: Double($0.offset + 1), text: $0.element) }
        let first = SharedDocPost(kind: .doc, docID: docID, title: trimmedTitle, titleRev: 1)
        guard let posts = try? SharedDocPost.chunked(blocks, first: first, rest: .blocks) else {
            notice = "One paragraph is too long to share. Break it into shorter paragraphs and try again."
            return nil
        }
        let invitees = people.filter { $0.key != own && $0.value != .owner }
        let shown = PhotoReferences.ids(in: text)
        let going = photos.filter { shown.contains($0.id) }
        do {
            // Sent before there's a room, so a photo that won't go leaves nothing half shared.
            let sent = try await seal(going, through: rooms)
            let photoPosts = try SharedDocPhoto.posts(sent, docID: docID).map { try $0.encoded() }
            // Invite at room creation so the room's first posts encrypt for every invitee immediately
            // and handle-only shares go through in one server round-trip.
            let room = try await rooms.create(inviting: invitees)
            do {
                // The doc's first post starts it, then its photos, then the rest of its words.
                for post in Array(posts.prefix(1)) + photoPosts + Array(posts.dropFirst()) { try await rooms.post(post, to: room) }
            } catch {
                // Leave the empty room if the initial doc posts failed, so no "Waiting" stub lingers.
                try? await rooms.leave(room)
                throw error
            }
            if let me = own {
                let state = SharedDocState.seeded(
                    room: room, docID: docID, title: trimmedTitle, blocks: blocks, owner: me, invitees: invitees, photos: sent
                )
                seeded[room] = state
                if let index = docs.firstIndex(where: { $0.room == room }) { docs[index] = state } else { docs.append(state) }
                photoCache[room] = Dictionary(going.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            }
            if phase == .idle || phase == .loading { phase = .ready }
            return room
        } catch {
            show(error)
            return nil
        }
    }

    public func invite(_ typed: String, as role: SharedRole, to room: String) async -> Bool {
        let handle = Self.handle(typed)
        guard !handle.isEmpty, handle != own, role != .owner else { return false }
        return await perform(room) { rooms in
            try await rooms.invite(handle, as: role, to: room)
            // As when sharing: they get the room's key from the next post on, so the doc goes again for them.
            if let state = self.doc(room), state.isComplete, self.canEdit(room) {
                _ = try? await self.sendSnapshot(of: state, rooms: rooms)
            }
        }
    }

    public func accept(_ invite: SharedRoomInvite) async {
        guard await perform(invite.room, { try await $0.accept(invite.room) }) else { return }
        invites.removeAll { $0.room == invite.room }
    }

    /// Accepting from the list goes straight into the doc.
    public func acceptAndOpen(_ invite: SharedRoomInvite) async {
        await accept(invite)
        if doc(invite.room) != nil { requestedLinkedRoom = invite.room }
    }

    /// Quiet: whoever invited you isn't told.
    public func decline(_ invite: SharedRoomInvite) async {
        guard await perform(nil, { try await $0.decline(invite.room) }) else { return }
        invites.removeAll { $0.room == invite.room }
    }

    /// Owner only. The server enforces it too.
    public func setRole(_ role: SharedRole, for username: String, in room: String) async {
        await perform(room) { try await $0.setRole(role, for: username, in: room) }
    }

    /// They stop getting changes. What they already saw stays on their devices.
    public func remove(_ username: String, from room: String) async {
        await perform(room) { try await $0.remove(username, from: room) }
    }

    /// Leaves a shared doc. The owner must either hand ownership to someone else first or stop sharing,
    /// unless another joined owner already exists.
    public func leave(_ room: String) async -> Bool {
        let otherOwner = doc(room)?.members.contains { !$0.isInvited && $0.username != own && $0.role == .owner } ?? false
        guard !isOwner(room) || otherOwner else {
            notice = "You own this doc. Make someone else the owner first, or stop sharing it."
            return false
        }
        guard await perform(nil, { try await $0.leave(room) }) else { return false }
        seeded[room] = nil
        docs.removeAll { $0.room == room }
        return true
    }

    /// Makes `username` the owner and leaves the shared doc.
    public func handOverAndLeave(_ room: String, to username: String) async -> Bool {
        guard let state = doc(room), state.member(username)?.role.canEdit == true else {
            notice = "Only someone who can edit can become the owner."
            return false
        }
        // The server has taken the new owner by the time this returns, whether or not this phone has heard back.
        guard await perform(nil, { rooms in
            try await rooms.setRole(.owner, for: username, in: room)
            try await rooms.leave(room)
        }) else { return false }
        seeded[room] = nil
        docs.removeAll { $0.room == room }
        return true
    }

    /// Owner only: it goes from everyone else's Reader. Returns the doc as it stood.
    public func stopSharing(_ room: String) async -> (title: String, text: String)? {
        guard let state = doc(room), isOwner(room) else {
            notice = "Only the doc's owner can do that."
            return nil
        }
        let kept = (state.title, state.text)
        let done = await perform(nil) { rooms in
            try await rooms.post(try SharedDocPost(kind: .close, docID: state.docID).encoded(), to: room)
            for member in state.members where member.username != self.own {
                try? await rooms.remove(member.username, from: room)
            }
            try await rooms.leave(room)
        }
        guard done else { return nil }
        seeded[room] = nil
        docs.removeAll { $0.room == room }
        return kept
    }

    public func chatPartners() async -> [String] {
        await rooms?.chatPartners() ?? []
    }

    // MARK: Comments

    /// Sends a comment, or a change to one, after reading afresh that this person is still in the share.
    /// False when nothing was sent.
    public func comment(_ payload: String, in room: String) async -> Bool {
        guard let rooms else { return false }
        if own == nil { own = await rooms.ownUsername }
        do {
            let state = SharedDocState.build(room: room, history: try await rooms.historyForAccessCheck(of: room), seed: seeded[room])
            guard !state.isClosed, let own, let me = state.member(own), !me.isInvited else {
                throw SharedRoomError.notAllowed
            }
            if let change = GroupCommentChange.decode(payload) {
                var comments = state.comments
                guard change.apply(to: &comments, sender: own, level: SharedDocState.commentLevel(me.role)) else {
                    notice = "That comment can't be changed."
                    return false
                }
            } else if GroupDocCommentPost.decode(payload) == nil {
                return false
            }
            try await rooms.post(payload, to: room)
        } catch {
            if (error as? SharedRoomError) == .notAllowed {
                seeded[room] = nil
                docs.removeAll { $0.room == room }
            }
            if !error.isStop { show(error) }
            return false
        }
        await reload(room)
        return true
    }

    // MARK: Editing

    /// Posts what changed between `base` (the blocks the editor started from) and `text`. Returns the
    /// editor's new base, or nil when nothing was posted. It holds only what the editor shows: someone else's
    /// change that arrived meanwhile isn't in it, or the next save would take that change back out.
    public func save(_ room: String, base: [SharedBlock], text: String) async -> [SharedBlock]? {
        await save(room, base: base, text: text, photos: [])
    }

    /// `photos` are ones added since, which go before the words that show them.
    func save(_ room: String, base: [SharedBlock], text: String, photos: [NotePhoto]) async -> [SharedBlock]? {
        guard let state = doc(room) else { return nil }
        guard canEdit(room) else {
            notice = "You can view this doc. Ask its owner if you'd like to edit it."
            return nil
        }
        let changes = DocBlocks.changes(from: base, to: text, current: state.blocks)
        guard !changes.isEmpty else { return base }
        let first = SharedDocPost(kind: .blocks, docID: state.docID)
        guard let posts = try? SharedDocPost.chunked(changes, first: first, rest: .blocks) else {
            notice = "One paragraph is too long to share. Break it into shorter paragraphs."
            return nil
        }
        let shown = PhotoReferences.ids(in: changes.map(\.text).joined(separator: "\n"))
        let added = photos.filter { shown.contains($0.id) && state.photos[$0.id] == nil }
        // One put back, as by undo, is said again for anyone who joined while it was out.
        let before = PhotoReferences.ids(in: state.text)
        let back = state.photos.values.filter { shown.contains($0.id) && !before.contains($0.id) }
        let done = await perform(room) { rooms in
            let sent = try await self.seal(added, through: rooms)
            for post in try SharedDocPhoto.posts(sent + back, docID: state.docID) {
                try await rooms.post(try post.encoded(), to: room)
                if let sender = self.own { self.applyLocally(post, room: room, sender: sender) }
            }
            for photo in added { self.photoCache[room, default: [:]][photo.id] = photo }
            for post in posts { try await rooms.post(post, to: room) }
            if let sender = self.own {
                self.applyLocally(SharedDocPost(kind: .blocks, docID: state.docID, blocks: changes), room: room, sender: sender)
            }
        }
        return done ? DocBlocks.applying(changes, to: base) : nil
    }

    /// False when the new title didn't reach the room.
    @discardableResult
    public func rename(_ room: String, to title: String) async -> Bool {
        guard let state = doc(room), canEdit(room) else { return false }
        let trimmed = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(SharedDocPost.titleLimit))
        guard trimmed != state.title else { return true }
        let post = SharedDocPost(kind: .title, docID: state.docID, title: trimmed, titleRev: state.titleRev + 1)
        return await perform(room) {
            try await $0.post(try post.encoded(), to: room)
            if let sender = self.own { self.applyLocally(post, room: room, sender: sender) }
        }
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
extension SharedDocsModel {
    /// The mockup's Shared page, in memory only: with no rooms, nothing is read, sent or written.
    static func debugSample() -> SharedDocsModel {
        let model = SharedDocsModel(rooms: nil)
        func doc(_ room: String, _ title: String, _ text: String, with person: String) -> SharedDocState {
            SharedDocState.seeded(room: room, docID: UUID(), title: title,
                                  blocks: [SharedBlock(order: 1, text: text)], owner: "mckay",
                                  invitees: Dictionary([(person, .editor), ("priya", .editor)], uniquingKeysWith: { first, _ in first }),
                                  joined: [person])
        }
        var plan = doc("!sample-plan", "Day plan", "Leave at 7. Arches first.", with: "dana")
        for (number, sender, text) in [(1, "dana", "Should we start earlier?"), (2, "mckay", "7 is fine, the lot is open.")] {
            let body = (try? GroupDocCommentPost(text: text).encoded()) ?? ""
            plan.apply(.post(id: "$sample\(number)", sender: sender, date: Date(timeIntervalSinceNow: Double(number - 3) * 3600), body: body))
        }
        model.own = "mckay"
        model.profiles = ["dana": PublicProfile(username: "dana", displayName: "Dana Whitfield", bio: nil, photo: nil),
                          "priya": PublicProfile(username: "priya", displayName: "Priya Nair", bio: nil, photo: nil)]
        model.docs = [doc("!sample-route-notes", "Route notes", "North ridge.", with: "priya"), plan]
        model.invites = [SharedRoomInvite(room: "!sample-trail", inviter: "priya", date: Date())]
        model.phase = .ready
        return model
    }
}
#endif
