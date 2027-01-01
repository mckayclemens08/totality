import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups

/// Rooms in memory, enforcing power levels the way the server does: only someone at 75 or more invites,
/// removes or changes levels, and nobody can change someone at or above their own level.
@MainActor
final class FakeRooms: GroupRooms {
    struct Room {
        var kind: GroupRoomKind
        var creator: String
        var levels: [String: Int]
        var joined: Set<String>
        var invited: Set<String>
        var timeline: [SharedRoomEvent]
        var messageTypes: [String: String] = [:]
        var powerSettingsHistory: [RoomPowerSettings] = []
        /// What a group's or channel's own room asks for. Docs keep theirs in `powerSettingsHistory`.
        var rules = RoomPowerSettings(eventsDefault: 0)
        var touchedPinnedState = false
        var sessionRotations = 0
        var reachedStart = true
    }

    var me: String
    var rooms: [String: Room] = [:]
    var unavailableReason: String?
    var offline = false
    var changes: [String: [String: GroupMembershipChange]] = [:]
    var historyReads: [String] = []
    var accessCheckReads: [String] = []
    var beforeDocClaimPost: (@MainActor (String, GroupPost) async -> Void)?

    func membershipChange(in room: String) async -> GroupMembershipChange? {
        offline ? nil : changes[me]?[room]
    }

    var unknownMembership: Set<String> = []
    var throwAfterAccept: Set<String> = []
    var beforeGroups: (() async -> Void)?
    var failAccept: Set<String> = []
    /// Totality's server (Tuwunel) leaves power levels out of an invitation, so it never tells the role.
    var tellsInviteRole = false
    var onAccept: ((String) -> Void)?
    var failKick: Set<String> = []
    var ignoreKick = Set<String>()
    var failLeave: Set<String> = []
    var failInvite: Set<String> = []
    var failLevel: Set<String> = []
    var failLevelFor: Set<String> = []
    /// Refuses a change to someone's level, then goes offline so nothing can be read back.
    var refuseLevelThenGoOffline = false
    var afterSetLevel: ((String) -> Void)?
    var failRotate: Set<String> = []
    var rotatedRooms: [String] = []
    var beforeFreshMembers: (@MainActor (String) async -> Void)?
    /// Runs while a level is on its way to the server, with the room and whose it is.
    var beforeLevel: (@MainActor (String, String) async -> Void)?
    var beforeAccessCheck: (@MainActor (String) async -> Void)?
    var failAccessCheck: Set<String> = []
    /// Every invitation, joining, leaving and removal is a new event, as on the server.
    private var memberEvents: [String: [String: String]] = [:]
    /// Everyone invited, in order, by whom.
    private(set) var sentInvites: [(room: String, who: String, by: String)] = []

    private func changed(_ who: String, in room: String) { memberEvents[room, default: [:]][who] = "$\(UUID().uuidString)" }

    func lastMembershipEvent(of username: String, in room: String) async throws -> String? {
        if offline { throw SharedRoomError.unavailable("Offline") }
        guard rooms[room]?.joined.contains(me) == true else { throw SharedRoomError.notAllowed }
        return memberEvents[room]?[username]
    }
    var failCreateAfter: Int?
    var onCreate: (() -> Void)?
    var beforePost: (() -> Void)?
    var afterPost: (() -> Void)?
    var failPostTo: Set<String> = []
    /// Refuses only some of what's posted to a doc's room, by its words.
    var failDocPost: ((String) -> Bool)?
    var delayed: Set<String> = []
    var failListing: Set<String> = []
    var loseReceipt: Set<GroupPost.Kind> = []
    var uploadedBlobs: [String: Data] = [:]
    var uploadBlobHandler: (@Sendable (URL, @Sendable (Double) -> Void) async throws -> String)?
    private var made = 0

    init(me: String = "mckay") { self.me = me }

    var ownUsername: String? { get async { me } }

    func uploadEncryptedBlob(_ file: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> String {
        try Task.checkCancellation()
        if let uploadBlobHandler {
            return try await uploadBlobHandler(file, progress)
        }
        let data = try Data(contentsOf: file)
        progress(1)
        let key = "mxc://usetotality.com/\(UUID().uuidString.lowercased())"
        uploadedBlobs[key] = data
        return key
    }

    func downloadEncryptedBlob(from location: String) async throws -> Data {
        guard let data = uploadedBlobs[location] else {
            throw SharedRoomError.notAllowed
        }
        return data
    }

    private func power(_ who: String, in room: Room) -> Int { who == room.creator ? 100 : room.levels[who] ?? 0 }

    func groups() async throws -> [String] {
        await beforeGroups?()
        return rooms.filter { $0.value.kind == .group && $0.value.joined.contains(me) }.map(\.key).sorted()
    }

    func invitedRole(for invite: SharedRoomInvite) async -> GroupRole? {
        guard tellsInviteRole, membership(in: invite.room) == .invited, await inviter(of: invite.room) == invite.inviter,
              let level = rooms[invite.room]?.levels[me] else { return nil }
        return GroupRole(rawValue: level)
    }

    func isGroupInvite(for invite: SharedRoomInvite) async -> Bool {
        guard rooms[invite.room]?.kind == .group, membership(in: invite.room) == .invited else { return false }
        return await inviter(of: invite.room) == invite.inviter
    }

    func invites() async throws -> [SharedRoomInvite] {
        rooms.filter { $0.value.kind == .group && $0.value.invited.contains(me) }
            .map { SharedRoomInvite(room: $0.key, inviter: $0.value.creator, date: nil) }.sorted { $0.room < $1.room }
    }

    func allocate(_ kind: GroupRoomKind, inviting people: [String: Int]) async throws -> GroupRoomAllocation {
        onCreate?()
        if let limit = failCreateAfter, made >= limit { throw SharedRoomError.failed("No more rooms.") }
        made += 1
        let id = "!r\(made):totality"
        let settings: [RoomPowerSettings] = kind == .doc ? [
            RoomPowerSettings(
                usersDefault: 0, eventsDefault: 25, stateDefault: 75,
                invite: 75, kick: 75, ban: 75, redact: 75,
                users: people,
                events: [
                    "m.room.join_rules": 100,
                    "m.room.history_visibility": 100,
                    "m.room.name": 100,
                    "m.room.topic": 100,
                    "m.room.encryption": 100,
                    "m.room.tombstone": 100,
                    "m.room.guest_access": 100,
                    "m.room.server_acl": 100,
                    "m.room.power_levels": 100,
                    "m.room.encrypted": 25,
                ],
                sender: me
            )
        ] : []
        rooms[id] = Room(
            kind: kind, creator: me, levels: people, joined: [me], invited: Set(people.keys),
            timeline: [.roles(people.merging([me: 100]) { a, _ in a })],
            powerSettingsHistory: settings
        )
        return GroupRoomAllocation(id: id, arrived: !delayed.contains(id))
    }

    /// The old room each new one says it follows.
    var follows: [String: String] = [:]
    /// People whose settings don't let anyone in this group invite them.
    var refusesInvites: Set<String> = []
    /// How many more invitations to following rooms the server takes. Nil is no limit.
    var invitesLeft: Int?

    /// Which handover each new room says it was made for.
    var handovers: [String: UUID] = [:]
    /// Invitations to these show less than it takes to check them.
    var showsLittle: Set<String> = []
    /// What each old room says about who accepted, and who wrote that.
    private(set) var allowedMoves: [String: (heir: String, id: UUID, by: String, until: Date)] = [:]
    /// Each person's device, when they have more than one.
    var devices: [String: String] = [:]
    var deviceID: String? { get async { devices[me] ?? "\(me)-phone" } }

    func successor(_ room: String) async -> GroupSuccessor? {
        guard let r = rooms[room], let membership = membership(in: room), membership != .left, let old = follows[room], let id = handovers[room],
              membership == .joined || !showsLittle.contains(room) else { return nil }
        return GroupSuccessor(maker: r.creator, old: old, handover: id, isEncrypted: true, isGroup: r.kind == .group)
    }

    func allowMove(by heir: String, handover: UUID, until: Date, in room: String) async throws {
        guard let r = rooms[room], r.joined.contains(me), power(me, in: r) >= 75 else { throw SharedRoomError.notAllowed }
        allowedMoves[room] = (heir, handover, me, until)
    }

    func endMove(in room: String) async throws {
        guard let r = rooms[room], r.joined.contains(me), power(me, in: r) >= 75 else { throw SharedRoomError.notAllowed }
        allowedMoves[room] = nil
    }

    func allocate(_ kind: GroupRoomKind, following old: String, handover: UUID, levels: [String: Int], redact: Int?) async throws -> GroupRoomAllocation {
        guard let before = rooms[old], before.joined.contains(me) else { throw SharedRoomError.notAllowed }
        let people = levels.filter { $0.key != me }
        let made = try await allocate(kind, inviting: people)
        rooms[made.id]?.invited = []
        rooms[made.id]?.rules = before.rules
        if let redact { rooms[made.id]?.rules.redact = redact }
        if var settings = before.powerSettingsHistory.last {
            settings.users = people
            settings.sender = me
            rooms[made.id]?.powerSettingsHistory = [settings]
        }
        follows[made.id] = old
        handovers[made.id] = handover
        return made
    }

    /// The room's own first event hasn't reached this phone.
    var hidesPredecessor = false
    func predecessor(of room: String) async throws -> String? {
        guard !hidesPredecessor, membership(in: room) == .joined else { throw SharedRoomError.unavailable("Not here yet") }
        return follows[room]
    }

    func successors(of old: Set<String>) async throws -> [String: [String]] {
        var found: [String: [String]] = [:]
        for (new, from) in follows where old.contains(from) && rooms[new]?.creator == me && membership(in: new) == .joined {
            found[from, default: []].append(new)
        }
        return found.mapValues { $0.sorted() }
    }

    func bringAlong(_ username: String, to room: String) async throws -> GroupBringAlong {
        if refusesInvites.contains(username) { return .refused }
        if let left = invitesLeft {
            guard left > 0 else { return .later }
            invitesLeft = left - 1
        }
        try await inviteOnly(username, to: room)
        return .invited
    }

    private func mayChangeLevels(in r: Room) -> Bool { power(me, in: r) >= (r.kind == .doc ? 100 : 75) }

    func power(of room: String) async throws -> GroupRoomPower {
        let members = try await freshMembers(of: room)
        guard let r = rooms[room] else { throw SharedRoomError.notAllowed }
        var rules = r.kind == .doc ? r.powerSettingsHistory.last ?? RoomPowerSettings() : r.rules
        // Room version 12 never lists the creator.
        rules.users = r.levels.filter { $0.key != r.creator }
        return GroupRoomPower(members: members, rules: rules)
    }

    func change(_ change: RoomLevelChange, in room: String) async throws {
        guard !failLevel.contains(room) else { throw SharedRoomError.failed("Level failed.") }
        guard var r = rooms[room], r.joined.contains(me), mayChangeLevels(in: r) else { throw SharedRoomError.notAllowed }
        let mine = power(me, in: r)
        for (user, level) in change.users {
            guard user != r.creator, level <= mine, user == me || (r.levels[user] ?? 0) < mine else { throw SharedRoomError.notAllowed }
            r.levels[user] = level
        }
        for (new, now) in [(change.eventsDefault, r.rules.eventsDefault), (change.invite, r.rules.invite), (change.kick, r.rules.kick), (change.redact, r.rules.redact)] {
            if let new, max(new, now) > mine { throw SharedRoomError.notAllowed }
        }
        if let level = change.eventsDefault { r.rules.eventsDefault = level }
        if let level = change.invite { r.rules.invite = level }
        if let level = change.kick { r.rules.kick = level }
        if let level = change.redact { r.rules.redact = level }
        r.timeline.append(.roles(r.levels.merging([r.creator: 100]) { a, _ in a }))
        if r.kind == .doc {
            var next = r.powerSettingsHistory.last ?? RoomPowerSettings()
            next.users = r.levels
            next.sender = me
            r.powerSettingsHistory.append(next)
        }
        rooms[room] = r
    }

    func inviteOnly(_ username: String, to room: String) async throws {
        guard !locked.contains(room), !failInvite.contains(room) else { throw SharedRoomError.failed("Invite failed.") }
        guard var r = rooms[room], r.joined.contains(me), power(me, in: r) >= (r.kind == .doc ? 75 : r.rules.invite) else { throw SharedRoomError.notAllowed }
        guard !r.joined.contains(username) else { throw SharedRoomError.notAllowed }
        r.invited.insert(username)
        invitedAt[room, default: [:]][username] = r.timeline.count
        rooms[room] = r
        changed(username, in: room)
        sentInvites.append((room, username, me))
    }

    func invite(_ username: String, level: Int, to room: String) async throws {
        guard !locked.contains(room), !failInvite.contains(room) else { throw SharedRoomError.failed("Invite failed.") }
        guard var r = rooms[room], power(me, in: r) >= 75, level <= power(me, in: r) else { throw SharedRoomError.notAllowed }
        // An admin can't change a doc's levels, so whoever they invite keeps theirs.
        let changesLevels = r.kind != .doc || power(me, in: r) >= 100
        guard changesLevels || r.levels[username] ?? 0 <= level else { throw SharedRoomError.notAllowed }
        if changesLevels { r.levels[username] = level }
        r.invited.insert(username)
        changed(username, in: room)
        sentInvites.append((room, username, me))
        if !r.joined.contains(username) { invitedAt[room, default: [:]][username] = r.timeline.count }
        r.timeline.append(.roles(r.levels.merging([r.creator: 100]) { a, _ in a }))
        if r.kind == .doc {
            var next = r.powerSettingsHistory.last ?? RoomPowerSettings()
            next.users = r.levels
            next.sender = me
            r.powerSettingsHistory.append(next)
        }
        rooms[room] = r
    }

    func roomMemberState(for mxid: String, in room: String) async throws -> GroupRoomMemberState? {
        guard let r = rooms[room], let name = mxid.dropFirst().split(separator: ":").first.map(String.init) else { return nil }
        let membership = r.joined.contains(name) ? "join" : r.invited.contains(name) ? "invite" : "leave"
        return GroupRoomMemberState(membership: membership, sender: nil, eventId: nil, powerLevel: power(name, in: r),
                                    previousEventId: acceptedInvites[room + " " + name],
                                    previousMembership: acceptedInvites[room + " " + name] == nil ? nil : "invite")
    }

    /// The invitation someone joined with, by room and name.
    var acceptedInvites: [String: String] = [:]

    func setLevel(_ newLevel: Int, for username: String, in room: String) async throws {
        await beforeLevel?(room, username)
        if refuseLevelThenGoOffline {
            offline = true
            throw SharedRoomError.notAllowed
        }
        guard !failLevel.contains(room), !failLevelFor.contains(username.lowercased()) else { throw SharedRoomError.failed("Level failed.") }
        // A doc's levels take its maker, as on the server. Any other room's take an admin.
        guard var r = rooms[room], mayChangeLevels(in: r), power(username, in: r) < power(me, in: r), newLevel <= power(me, in: r) else { throw SharedRoomError.notAllowed }
        r.levels[username] = newLevel
        r.timeline.append(.roles(r.levels.merging([r.creator: 100]) { a, _ in a }))
        if r.kind == .doc {
            var next = r.powerSettingsHistory.last ?? RoomPowerSettings()
            next.users = r.levels
            next.sender = me
            r.powerSettingsHistory.append(next)
        }
        rooms[room] = r
        afterSetLevel?(room)
    }

    func remove(_ username: String, from room: String) async throws {
        if ignoreKick.contains(username) { return }
        guard !failKick.contains(room) else { throw SharedRoomError.failed("Kick failed.") }
        guard var r = rooms[room], r.joined.contains(me), power(me, in: r) >= (r.kind == .doc ? 75 : r.rules.kick), power(username, in: r) < power(me, in: r) else { throw SharedRoomError.notAllowed }
        changes[username, default: [:]][room] = .kicked(by: me, eventID: UUID().uuidString)
        r.joined.remove(username)
        r.invited.remove(username)
        rooms[room] = r
        changed(username, in: room)
    }

    func accept(_ room: String) async throws {
        onAccept?(room)
        if failAccept.contains(room) { throw SharedRoomError.notAllowed }
        guard var r = rooms[room], r.invited.contains(me) else { throw SharedRoomError.failed("No invite.") }
        r.invited.remove(me)
        changes[me]?[room] = nil
        r.joined.insert(me)
        rooms[room] = r
        changed(me, in: room)
        if throwAfterAccept.contains(room) { throw SharedRoomError.failed("Response lost.") }
    }

    func leave(_ room: String) async throws {
        guard !failLeave.contains(room) else { throw SharedRoomError.failed("Leave failed.") }
        changes[me, default: [:]][room] = .ownLeave
        rooms[room]?.joined.remove(me)
        rooms[room]?.invited.remove(me)
        changed(me, in: room)
    }

    var locked = Set<String>()
    var failLock = false
    var rosterReads = 0
    var afterRoster: (() async -> Void)?

    func lockChannel(_ room: String) async throws {
        guard !failLock, rooms[room]?.creator == me else { throw SharedRoomError.notAllowed }
        locked.insert(room)
    }

    var forgotten = Set<String>()
    var failForget = Set<String>()
    func forget(_ room: String) async throws {
        guard membership(in: room) == .left, !failForget.contains(room) else { throw SharedRoomError.notAllowed }
        forgotten.insert(room)
    }

    func channelOccupants(_ room: String) async throws -> Set<String> {
        guard locked.contains(room) || rooms[room]?.kind == .doc else { throw SharedRoomError.notAllowed }
        let result = Set(try await members(of: room).map(\.username))
        rosterReads += 1
        if rosterReads == 2 { await afterRoster?() }
        return result
    }

    func membership(in room: String) -> GroupMembership? {
        guard !unknownMembership.contains(room), let r = rooms[room] else { return nil }
        if r.joined.contains(me) { return .joined }
        if r.invited.contains(me) { return .invited }
        return .left
    }

    var inviters: [String: String] = [:]

    func channelInvites() async throws -> [SharedRoomInvite] {
        rooms.filter { $0.value.kind == .channel && $0.value.invited.contains(me) }
            .map { SharedRoomInvite(room: $0.key, inviter: inviters[$0.key] ?? $0.value.creator, date: nil) }
    }

    func docInvites() async throws -> [SharedRoomInvite] {
        rooms.filter { $0.value.kind == .doc && $0.value.invited.contains(me) }
            .map { SharedRoomInvite(room: $0.key, inviter: inviters[$0.key] ?? $0.value.creator, date: nil) }
    }

    func inviter(of room: String) async -> String? { inviters[room] ?? rooms[room]?.creator }

    func isChannelRoom(_ room: String) async -> Bool? { rooms[room].map { $0.kind == .channel } }

    func isDocRoom(_ room: String) async -> Bool? { isShut ? nil : rooms[room].map { $0.kind == .doc } }

    func members(of room: String) async throws -> [SharedRoomMember] {
        guard let r = rooms[room], r.joined.contains(me) else { throw SharedRoomError.notAllowed }
        let joined = r.joined.map { SharedRoomMember(username: $0, level: power($0, in: r)) }
        let invited = r.invited.map { SharedRoomMember(username: $0, level: power($0, in: r), isInvited: true) }
        return (joined + invited).sorted { $0.username < $1.username }
    }

    func freshMembers(of room: String) async throws -> [SharedRoomMember] {
        try checkOpen()
        if offline { throw SharedRoomError.unavailable("Offline") }
        await beforeFreshMembers?(room)
        return try await members(of: room)
    }

    /// The real server's behaviour: nobody can decrypt what was posted before they were invited.
    var hidesEarlierPosts = false
    private var invitedAt: [String: [String: Int]] = [:]

    /// The person's phone never got the key to anything posted so far.
    func loseKeys(of username: String, in room: String) {
        hidesEarlierPosts = true
        invitedAt[room, default: [:]][username] = rooms[room]?.timeline.count ?? 0
    }

    func history(of room: String) async throws -> SharedRoomHistory {
        historyReads.append(room)
        if failHistory.contains(room) { throw SharedRoomError.unavailable("Offline") }
        guard let r = rooms[room] else { throw SharedRoomError.failed("No room.") }
        let readableFrom = hidesEarlierPosts ? invitedAt[room]?[me] ?? 0 : 0
        let timeline = r.timeline.enumerated().map { index, event -> SharedRoomEvent in
            guard index < readableFrom, case .post(let id, let sender, let date, _) = event else { return event }
            return .unreadable(id: id, sender: sender, date: date)
        }
        .filter { if case .post(let id, _, _, _) = $0 { !hidesRedacted || !redactions.contains(id) } else { true } }
        var history = SharedRoomHistory(events: timeline, members: try await members(of: room), isEncrypted: true)
        history.reachedStart = r.reachedStart
        history.messageTypes = r.messageTypes
        history.powerSettingsHistory = r.powerSettingsHistory
        history.touchedPinnedState = r.touchedPinnedState
        if hidesRedacted {
            history.removals = r.timeline.compactMap { event in
                guard case .post(let id, let sender, let date, _) = event, redactions.contains(id) else { return nil }
                return SharedRoomRemoval(id: id, sender: sender, date: date)
            }
        }
        return history
    }

    func historyForAccessCheck(of room: String) async throws -> SharedRoomHistory {
        try checkOpen()
        await beforeAccessCheck?(room)
        if offline || failAccessCheck.contains(room) { throw SharedRoomError.unavailable("Offline") }
        accessCheckReads.append(room)
        return try await history(of: room)
    }

    var incompleteHistory: Set<String> = []

    func publicationHistory(of room: String) async throws -> SharedRoomHistory {
        try checkOpen()
        var result = try await history(of: room)
        if incompleteHistory.contains(room) {
            result = SharedRoomHistory(events: [], members: result.members, isEncrypted: true)
            result.reachedStart = false
        }
        return result
    }

    /// How many more posts go through before this phone stops, as when the app is closed. Nil is no limit.
    var postsLeft: Int?

    private func countPost() throws {
        guard let left = postsLeft else { return }
        guard left > 0 else { throw SharedRoomError.failed("The app was closed.") }
        postsLeft = left - 1
    }

    /// The message store closes while Totality is in the background.
    var isShut = false
    private func checkOpen() throws {
        if isShut { throw SharedRoomError.stillOpening }
    }

    /// The next post goes through, and its answer is lost.
    var loseNextReply = false

    func post(_ body: String, to room: String) async throws {
        try checkOpen()
        beforePost?()
        try countPost()
        let post = GroupPost.decode(body)
        if post?.kind == .channel, let id = post?.room, failListing.contains(id) {
            throw SharedRoomError.failed("Listing failed.")
        }
        if let post, post.kind == .doc {
            await beforeDocClaimPost?(room, post)
        }
        if failPostTo.contains(room) { throw SharedRoomError.failed("Couldn’t publish room.") }
        guard let r = rooms[room] else { throw SharedRoomError.failed("No room.") }
        if r.kind != .doc, power(me, in: r) < r.rules.eventsDefault { throw SharedRoomError.notAllowed }
        let eid = UUID().uuidString
        rooms[room]!.timeline.append(.post(id: eid, sender: me, date: .now, body: body))
        if let kind = post?.kind, loseReceipt.remove(kind) != nil { throw SharedRoomError.deliveryUnknown }
        if loseNextReply { loseNextReply = false; throw SharedRoomError.deliveryUnknown }
        afterPost?()
    }

    func post(_ body: String, msgtype: String, to room: String) async throws {
        try checkOpen()
        try countPost()
        if failPostTo.contains(room) { throw SharedRoomError.failed("Couldn’t publish room.") }
        if failDocPost?(body) == true { throw SharedRoomError.failed("Couldn’t send it.") }
        guard let r = rooms[room], r.joined.contains(me) else { throw SharedRoomError.notAllowed }
        if r.kind == .doc, power(me, in: r) < 25 { throw SharedRoomError.notAllowed }
        let eid = UUID().uuidString
        rooms[room]!.messageTypes[eid] = msgtype
        rooms[room]!.timeline.append(.post(id: eid, sender: me, date: .now, body: body))
    }

    func rotateSession(in room: String) async throws {
        if failRotate.contains(room) { throw SharedRoomError.failed("Rotation failed.") }
        rotatedRooms.append(room)
        rooms[room]?.sessionRotations += 1
    }

    var privateMessages: [(sender: String, recipients: [String], title: String?, text: String, date: Date)] = []
    func privateEvents(in group: Group) async -> [SharedRoomEvent] {
        privateMessages.enumerated().compactMap { index, message in
            guard message.sender == me || message.recipients.contains(me),
                  let body = PrivatePost.post(in: message.text, group: group.room) else { return nil }
            return .post(id: "dm-\(index)", sender: message.sender, date: message.date, body: body)
        }
    }

    func sendPrivateMessage(_ text: String, to recipients: [String], title: String?) async throws {
        privateMessages.append((sender: me, recipients: recipients, title: title, text: text, date: .now))
    }

    /// The real server's behaviour: a removed post is gone from the history. Older tests were written without it.
    var hidesRedacted = false
    var redactions: [String] = []
    func redact(_ event: String, in room: String) async throws {
        if let r = rooms[room], power(me, in: r) < (r.kind == .doc ? 75 : r.rules.redact) {
            for case .post(let id, let sender, _, _) in r.timeline where id == event && sender != me { throw SharedRoomError.notAllowed }
        }
        redactions.append(event)
    }

    var counts: [String: Int] = [:]
    /// Rooms whose history can't be read just now.
    var failHistory: Set<String> = []
    func unreadCounts(_ rooms: [String]) async -> [String: Int] { counts.filter { rooms.contains($0.key) } }

    /// Someone else posting, as the server would let them.
    func post(_ body: String, to room: String, as sender: String) {
        rooms[room]!.timeline.append(.post(id: UUID().uuidString, sender: sender, date: .now, body: body))
    }
}

@MainActor
struct GroupsTests {
    @Test func namesFollowTheRules() {
        #expect(GroupNames.group("  Studio North ") == "Studio North")
        #expect(GroupNames.group("   ") == nil)
        #expect(GroupNames.group(String(repeating: "a", count: 61)) == nil)
        #expect(GroupNames.group("Two\nlines") == nil)
        #expect(GroupNames.channel("#Launch Plans") == "launch-plans")
        #expect(GroupNames.channel("-x") == nil)
        #expect(GroupNames.channel("a/b") == nil)
        #expect(GroupNames.channel(String(repeating: "a", count: 31)) == nil)
    }

    @Test func templatesStartWithTheirChannels() {
        #expect(GroupTemplate.workplace.channels == ["general", "random"])
        #expect(GroupTemplate.family.channels == ["chat"])
        #expect(GroupTemplate.club.channels == ["chat", "events"])
        #expect(GroupTemplate.empty.channels == ["general"])
    }

    @Test func postsRoundTripAndBadOnesAreDropped() throws {
        let post = GroupPost.channel("!abc:totality", name: "general", order: 0)
        #expect(try GroupPost.decode(post.encoded()) == post)
        #expect(GroupPost.decode(#"{"v":1,"kind":"channel","room":"!abc:totality","name":"Bad Name","order":0}"#) == nil)
        #expect(GroupPost.decode(#"{"v":1,"kind":"channel","room":"abc","name":"ok","order":0}"#) == nil)
        #expect(GroupPost.decode(#"{"v":2,"kind":"group","name":"X","template":"empty"}"#) == nil)
        #expect(GroupPost.decode("not json") == nil)
    }

    @Test func rolesRoundDownAndOnlyGoBelowYou() {
        #expect(GroupRole(level: 100) == .owner)
        #expect(GroupRole(level: 80) == .admin)
        #expect(GroupRole(level: 50) == .member)
        #expect(GroupRole(level: 10) == .guest)
        #expect(GroupRole(level: 0) == nil)
        #expect(GroupRole.admin.canChange(.member, to: .guest))
        #expect(!GroupRole.admin.canChange(.admin, to: .member))
        #expect(!GroupRole.admin.canChange(.member, to: .admin))
        #expect(!GroupRole.member.canChange(.guest, to: .member))
        #expect(GroupRole.owner.grantable == [.guest, .member, .admin])
    }

    @Test func onlyAdminPostsCount() throws {
        let group = try GroupPost.group(name: "Studio North", template: .workplace, showStatus: false).encoded()
        let fake = try GroupPost.group(name: "Hijacked", template: .empty, showStatus: false).encoded()
        let channel = try GroupPost.channel("!c:totality", name: "general", order: 0).encoded()
        let history = SharedRoomHistory(events: [
            .roles(["mckay": 100, "priya": 50]),
            .post(id: "1", sender: "mckay", date: .now, body: group),
            .post(id: "2", sender: "mckay", date: .now, body: channel),
            .post(id: "3", sender: "priya", date: .now, body: fake),
            .post(id: "4", sender: "priya", date: .now, body: try GroupPost.channelRemoved("!c:totality").encoded()),
        ], members: [SharedRoomMember(username: "mckay", role: .owner), SharedRoomMember(username: "priya", role: .editor)], isEncrypted: true)
        let read = try #require(Group.reading(history, room: "!g:totality"))
        #expect(read.name == "Studio North")
        #expect(read.channels.map(\.name) == ["general"])
        #expect(read.role(of: "priya") == .member)
    }

    @Test func aDemotedAdminsLaterPostsDontCount() throws {
        let history = SharedRoomHistory(events: [
            .roles(["mckay": 100, "sam": 75]),
            .post(id: "1", sender: "sam", date: .now, body: try GroupPost.group(name: "Club", template: .club, showStatus: false).encoded()),
            .roles(["mckay": 100, "sam": 50]),
            .post(id: "2", sender: "sam", date: .now, body: try GroupPost.group(name: "Renamed", template: .club, showStatus: false).encoded()),
        ], members: [], isEncrypted: true)
        #expect(Group.reading(history, room: "!g:totality")?.name == "Club")
    }

    @Test func anUnencryptedRoomIsNeverRead() throws {
        let history = SharedRoomHistory(events: [
            .roles(["mckay": 100]),
            .post(id: "1", sender: "mckay", date: .now, body: try GroupPost.group(name: "X", template: .empty, showStatus: false).encoded()),
        ], members: [], isEncrypted: false)
        #expect(Group.reading(history, room: "!g:totality") == nil)
    }

    @Test func makingAGroupMakesItsChannels() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let room = try #require(await model.create(name: "Studio North", template: .workplace, showStatus: false))
        let group = try #require(model.group(room))
        #expect(group.name == "Studio North")
        #expect(model.channels(of: group).map(\.name) == ["general", "random", "forum", "calendar", "wiki", "admin-wiki"])
        #expect(model.ownRole(in: group) == .owner)
        #expect(model.phase == .ready)
    }

    @Test func creationProgressFollowsRoomWork() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        var stages: [GroupsModel.CreationProgress] = []
        rooms.onCreate = { [weak model] in
            if let progress = model?.creationProgress { stages.append(progress) }
        }
        _ = try #require(await model.create(name: "Studio North", template: .workplace, showStatus: false))
        #expect(stages.map(\.stage) == ["Creating group…", "Setting up #general", "Setting up #random",
            "Setting up Forum", "Setting up Calendar", "Setting up Wiki", "Setting up Admin wiki"])
        #expect(stages.map(\.completed) == Array(0..<7))
        #expect(stages.allSatisfy { $0.total == 7 })
        #expect(model.creationProgress == nil)
        #expect(model.pendingSetup == nil)
    }

    @Test func syncTimeoutPreservesBothAllocatedIDs() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        rooms.delayed = ["!r1:totality", "!r2:totality"]
        let initial = await model.create(name: "Sunday dinners", template: .family, showStatus: false)
        #expect(initial == nil)
        #expect(model.pendingSetup?.room == "!r1:totality")
        #expect(rooms.rooms["!r1:totality"]?.timeline.count == 1)
        let group = try #require(await model.retryCreation())
        #expect(group == "!r1:totality")
        #expect(model.pendingSetup?.missing.first?.room == "!r2:totality")
        #expect(rooms.rooms["!r2:totality"]?.timeline.count == 1)
        rooms.delayed = []
        _ = await model.retryCreation()
        #expect(model.pendingSetup == nil)
        #expect(model.group(group)?.channels.first?.room == "!r2:totality")
        #expect(rooms.rooms.count == 6)
    }

    @Test func listingFailureDoesNotRepeatSuccessfulBinding() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        rooms.failListing = ["!r2:totality"]
        let group = try #require(await model.create(name: "Sunday dinners", template: .family, showStatus: false))
        let bound = try #require(rooms.rooms["!r2:totality"]?.timeline)
        #expect(bound.count == 2)
        #expect(model.pendingSetup?.missing.count == 1)
        rooms.failListing = []
        _ = await model.retryCreation()
        #expect(rooms.rooms["!r2:totality"]?.timeline == bound)
        #expect(model.group(group)?.channels.count == 5)
        #expect(model.pendingSetup == nil)
    }

    @Test func lostReceiptsAreReconciledInEachTargetRoom() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        rooms.loseReceipt = [.group, .binding, .channel]
        await model.create(name: "Sunday dinners", template: .family, showStatus: false)
        #expect(model.pendingSetup?.posted == false)
        rooms.incompleteHistory = ["!r1:totality"]
        let uncertain = await model.retryCreation()
        #expect(uncertain == nil)
        #expect(rooms.rooms["!r1:totality"]?.timeline.count == 2)
        rooms.incompleteHistory = []
        let group = try #require(await model.retryCreation())
        #expect(model.pendingSetup?.missing.count == 2)
        _ = await model.retryCreation()
        #expect(model.pendingSetup == nil)
        #expect(rooms.rooms[group]?.timeline.count == 7) // roles, details and five listings
        for room in rooms.rooms.values where room.kind == .channel {
            #expect(room.timeline.count == 2) // roles and one binding
        }
    }

    @Test func reopenedSheetResumesOriginalTemplateAndRoom() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        rooms.failListing = ["!r2:totality"]
        let id = try #require(await model.create(name: "Sunday dinners", template: .family, showStatus: false))
        var dismissed = false
        let original = NewGroupView(model: model) { room in dismissed = room == nil }
        original.dismissSheet()
        #expect(dismissed)
        model.notice = nil
        let reopened = NewGroupView(model: model) { _ in }
        #expect(reopened.name == "Sunday dinners")
        #expect(reopened.template == .family)
        #expect(reopened.retrying && reopened.canSubmit)
        rooms.failListing = []
        let resumed = await model.retryCreation(in: id)
        #expect(resumed == id)
        #expect(model.pendingSetup == nil)
        #expect(rooms.rooms.count == 6)
    }

    @Test func creationChecksItsOwnReadWhileNewerLoadIsSuspended() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (resume, release) = AsyncStream<Void>.makeStream()
        var newer: Task<Void, Never>?
        rooms.beforeGroups = {
            rooms.beforeGroups = {
                signal.finish()
                for await _ in resume {}
            }
            newer = Task { await model.load() }
            for await _ in started {}
        }
        let id = await model.create(name: "Sunday dinners", template: .family, showStatus: false)
        #expect(id != nil)
        #expect(model.groups.isEmpty)
        #expect(model.pendingSetup == nil)
        #expect(model.notice == nil)
        release.finish()
        await newer?.value
        #expect(model.groups.first?.room == id)
    }

    @Test func retryReusesAllocatedRoomsAfterPostFailures() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        rooms.failPostTo = ["!r1:totality"]
        let failed = await model.create(name: "Sunday dinners", template: .family, showStatus: false)
        #expect(failed == nil)
        rooms.failPostTo = ["!r3:totality"]
        let room = try #require(await model.retryCreation())
        #expect(room == "!r1:totality")
        #expect(model.pendingSetup?.missing.map(\.label) == ["Forum"])
        rooms.failPostTo = []
        let resumed = await model.retryCreation()
        #expect(resumed == room)
        #expect(rooms.rooms.count == 6)
        #expect(model.group(room)?.channels.first { $0.kind == .forum }?.room == "!r3:totality")
        #expect(model.pendingSetup == nil)
        #expect(model.notice == nil)
    }

    @Test func retryAfterFailedRefreshOnlyReloads() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        rooms.unavailableReason = "Offline"
        let room = try #require(await model.create(name: "Trail club", template: .club, showStatus: false))
        #expect(model.phase == .unavailable("Offline"))
        #expect(model.pendingSetup?.missing.isEmpty == true)
        rooms.unavailableReason = nil
        rooms.failCreateAfter = 0
        let retried = await model.retryCreation()
        #expect(retried == room)
        #expect(model.pendingSetup == nil)
        #expect(model.group(room)?.name == "Trail club")
        #expect(rooms.rooms.count == 7)
    }

    @Test func aChannelThatFailsIsNamed() async throws {
        let rooms = FakeRooms()
        rooms.failCreateAfter = 2
        let model = GroupsModel(rooms: rooms)
        let room = try #require(await model.create(name: "Studio North", template: .workplace, showStatus: false))
        #expect(model.group(room)?.channels.map(\.name) == ["general"])
        #expect(model.notice?.contains("#random") == true)
        let general = try #require(model.group(room)?.channels.first)
        rooms.failCreateAfter = 5
        let partial = await model.retryCreation()
        #expect(partial == room)
        #expect(model.pendingSetup?.missing.map(\.kind) == [.wiki, .adminWiki])
        rooms.failCreateAfter = nil
        let resumed = await model.retryCreation()
        #expect(resumed == room)
        #expect(model.pendingSetup == nil)
        #expect(model.notice == nil)
        #expect(rooms.rooms.count == 7)
        let group = try #require(model.group(room))
        #expect(group.channels.first == general)
        #expect(model.channels(of: group).map(\.name) == ["general", "random", "forum", "calendar", "wiki", "admin-wiki"])
        let again = await model.retryCreation()
        #expect(again == nil)
    }

    @Test func membersGoIntoEveryChannelAndGuestsIntoNone() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let room = try #require(await model.create(name: "Family", template: .club, showStatus: false))
        #expect(try await model.invite("@Priya", as: .member, to: #require(model.group(room))))
        #expect(try await model.invite("sam", as: .guest, to: #require(model.group(room))))
        let group = try #require(model.group(room))
        for channel in group.channels where channel.kind != .adminWiki {
            #expect(rooms.rooms[channel.room]?.invited == ["priya"])
            #expect(rooms.rooms[channel.room]?.levels["priya"] == GroupRole.member.rawValue)
        }
        #expect(rooms.rooms[room]?.invited.contains("sam") == true)
        #expect(rooms.rooms[room]?.levels["sam"] == GroupRole.guest.rawValue)
    }

    @Test func guestsAreAddedAndRemovedOneChannelAtATime() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let room = try #require(await model.create(name: "Studio", template: .club, showStatus: false))
        #expect(try await model.invite("sam", as: .guest, to: #require(model.group(room))))
        rooms.rooms[room]?.invited.remove("sam")
        rooms.rooms[room]?.joined.insert("sam")
        await model.load()
        let group = try #require(model.group(room))
        let sam = try #require(group.members.first { $0.username == "sam" })
        #expect(sam.role == .guest && !sam.isInvited)
        let choices = model.guestChannelChoices(in: group)
        #expect(!choices.contains { $0.kind == .adminWiki })
        let first = try #require(choices.first), second = try #require(choices.dropFirst().first)
        #expect(try await model.guestChannels(of: sam, in: group).isEmpty)

        #expect(await model.setGuestChannels([first.room, second.room], for: sam, in: group)?.isDone == true)
        #expect(rooms.rooms[first.room]?.invited.contains("sam") == true)
        #expect(rooms.rooms[first.room]?.levels["sam"] == GroupRole.guest.rawValue)
        #expect(try await model.guestChannels(of: sam, in: group) == [first.room, second.room])
        for other in choices.dropFirst(2) { #expect(rooms.rooms[other.room]?.invited.contains("sam") != true) }

        rooms.rooms[first.room]?.invited.remove("sam")
        rooms.rooms[first.room]?.joined.insert("sam")
        #expect(await model.setGuestChannels([second.room], for: sam, in: group)?.isDone == true)
        #expect(rooms.rooms[first.room]?.joined.contains("sam") == false)
        #expect(try await model.guestChannels(of: sam, in: group) == [second.room])

        // A removal that doesn't take is named, not reported as done.
        rooms.ignoreKick.insert("sam")
        #expect(await model.setGuestChannels([], for: sam, in: group)?.stillIn == [second.name])
        #expect(model.unfinishedRemovals[room]?["sam"] == [second.name])
    }

    @Test func onlyGuestsGetChannelChoicesAndOnlyFromManagers() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let room = try #require(await model.create(name: "Studio", template: .club, showStatus: false))
        #expect(try await model.invite("priya", as: .member, to: #require(model.group(room))))
        rooms.rooms[room]?.invited.remove("priya")
        rooms.rooms[room]?.joined.insert("priya")
        await model.load()
        let group = try #require(model.group(room))
        let priya = try #require(group.members.first { $0.username == "priya" })
        #expect(await model.setGuestChannels([], for: priya, in: group) == nil)
        #expect(model.notice?.contains("isn't a Guest") == true)
    }

    @Test func becomingAGuestLeavesEveryChannel() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let room = try #require(await model.create(name: "Studio", template: .club, showStatus: false))
        #expect(try await model.invite("priya", as: .member, to: #require(model.group(room))))
        rooms.rooms[room]?.invited.remove("priya")
        rooms.rooms[room]?.joined.insert("priya")
        await model.load()
        let group = try #require(model.group(room))
        let priya = try #require(group.members.first { $0.username == "priya" })
        #expect(await model.setRole(.guest, for: priya, in: group))
        #expect(rooms.rooms[room]?.levels["priya"] == GroupRole.guest.rawValue)
        for channel in group.channels { #expect(rooms.rooms[channel.room]?.invited.contains("priya") != true) }
    }

    @Test func aGuestInviteDoesntWaitOnChannels() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let room = try #require(await model.create(name: "Studio", template: .club, showStatus: false))
        let group = try #require(model.group(room))
        let channel = try #require(group.channels.first { $0.kind == .text })
        rooms.rooms[channel.room] = nil
        let fresh = GroupsModel(rooms: rooms)
        await fresh.load()
        let loaded = try #require(fresh.group(room))
        #expect(fresh.unchecked(in: loaded).map(\.room) == [channel.room])
        #expect(await fresh.invite("sam", as: .guest, to: loaded))
        #expect(await fresh.invite("priya", as: .member, to: try #require(fresh.group(room))) == false)
    }

    @Test func aFailedInviteCanBeFinished() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let room = try #require(await model.create(name: "Club", template: .club, showStatus: false))
        let group = try #require(model.group(room))
        rooms.failInvite = [group.channels[1].room]
        #expect(await model.invite("priya", as: .member, to: group) == false)
        #expect(model.notice?.contains("again") == true)
        rooms.failInvite = []
        #expect(try await model.invite("priya", as: .member, to: #require(model.group(room))))
        for channel in group.channels where channel.kind != .adminWiki { #expect(rooms.rooms[channel.room]?.invited == ["priya"]) }
    }

    @Test func anInviteFinishesAfterTheyJoinedTheGroup() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let room = try #require(await model.create(name: "Club", template: .club, showStatus: false))
        let group = try #require(model.group(room))
        rooms.failInvite = [group.channels[1].room]
        #expect(await model.invite("priya", as: .member, to: group) == false)
        rooms.me = "priya"
        try await rooms.accept(room)
        rooms.me = "mckay"
        rooms.failInvite = []
        await model.load()
        #expect(try await model.invite("priya", as: .member, to: #require(model.group(room))))
        #expect(rooms.rooms[group.channels[1].room]?.invited == ["priya"])
    }

    @Test func aDemotionThatMissesAChannelLeavesTheGroupRoleForRetry() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let room = try #require(await model.create(name: "Studio", template: .workplace, showStatus: false))
        #expect(try await model.invite("sam", as: .admin, to: #require(model.group(room))))
        let group = try #require(model.group(room))
        let sam = try #require(group.members.first { $0.username == "sam" })
        let stuck = group.channels[1].room
        rooms.failLevel = [stuck]
        #expect(await model.setRole(.member, for: sam, in: group) == false)
        #expect(rooms.rooms[room]?.levels["sam"] == GroupRole.admin.rawValue)
        #expect(model.unfinishedRoles[room]?["sam"] == ["random"])
        rooms.failLevel = []
        let again = try #require(model.group(room)?.members.first { $0.username == "sam" })
        #expect(try await model.setRole(.member, for: again, in: #require(model.group(room))))
        #expect(rooms.rooms[room]?.levels["sam"] == GroupRole.member.rawValue)
        #expect(rooms.rooms[stuck]?.levels["sam"] == GroupRole.member.rawValue)
        #expect(model.unfinishedRoles[room] == nil)
    }

    @Test func aPromotionThatMissesAChannelIsUndone() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let room = try #require(await model.create(name: "Studio", template: .workplace, showStatus: false))
        #expect(try await model.invite("sam", as: .member, to: #require(model.group(room))))
        let group = try #require(model.group(room))
        let sam = try #require(group.members.first { $0.username == "sam" })
        rooms.failLevel = [group.channels[1].room]
        #expect(await model.setRole(.admin, for: sam, in: group) == false)
        #expect(rooms.rooms[group.channels[0].room]?.levels["sam"] == GroupRole.member.rawValue)
        #expect(rooms.rooms[room]?.levels["sam"] == GroupRole.member.rawValue)
    }

    @Test func aChannelInviteFromSomeoneNotAnAdminIsntTakenUp() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Club", template: .empty, showStatus: false))
        #expect(try await owner.invite("priya", as: .member, to: #require(owner.group(room))))
        let extra = try await rooms.create(.channel, inviting: ["priya": 50])
        try await rooms.post(GroupPost.binding(to: room).encoded(), to: extra)
        try await rooms.post(GroupPost.channel(extra, name: "extra", order: 3).encoded(), to: room)
        rooms.inviters[extra] = "eve"
        rooms.me = "priya"
        try await rooms.accept(room)
        let priya = GroupsModel(rooms: rooms)
        await priya.load()
        #expect(rooms.membership(in: extra) == .invited)
        #expect(try priya.channels(of: #require(priya.group(room))).map(\.name) == ["general", "forum", "calendar", "wiki"])
    }

    @Test func aRoomThatDoesntNameTheGroupIsNoChannel() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let room = try #require(await model.create(name: "Club", template: .empty, showStatus: false))
        // Another channel room you're in, listed by this group, but bound to nothing.
        let other = try await rooms.create(.channel, inviting: [:])
        try await rooms.post(GroupPost.channel(other, name: "sneaky", order: 5).encoded(), to: room)
        // And one bound to a different group.
        let elsewhere = try await rooms.create(.channel, inviting: [:])
        try await rooms.post(GroupPost.binding(to: "!other:totality").encoded(), to: elsewhere)
        try await rooms.post(GroupPost.channel(elsewhere, name: "elsewhere", order: 6).encoded(), to: room)
        await model.load()
        let group = try #require(model.group(room))
        #expect(model.channels(of: group).map(\.name) == ["general", "forum", "calendar", "wiki", "admin-wiki"])
        // Rooms that fully read and never name the group are simply not channels; nothing is waiting.
        #expect(!model.isIncomplete)
    }

    @Test func inviteRepostsDetailsForLateJoiners() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let room = try #require(await model.create(name: "Family", template: .family, showStatus: false))
        let before = rooms.rooms[room]!.timeline.count
        #expect(try await model.invite("priya", as: .member, to: #require(model.group(room))))
        let posts = rooms.rooms[room]!.timeline.dropFirst(before).compactMap { event -> GroupPost? in
            if case .post(_, _, _, let body) = event { return GroupPost.decode(body) } else { return nil }
        }
        #expect(posts.map(\.kind) == [.snapshot])
        #expect(posts.first?.entries?.map(\.name) == ["chat", "forum", "calendar", "wiki", "admin-wiki"])
    }

    @Test func membersCantInviteOrAddChannels() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Club", template: .empty, showStatus: false))
        #expect(try await owner.invite("priya", as: .member, to: #require(owner.group(room))))
        rooms.me = "priya"
        try await rooms.accept(room)
        let priya = GroupsModel(rooms: rooms)
        await priya.load()
        let group = try #require(priya.group(room))
        #expect(priya.ownRole(in: group) == .member)
        #expect(priya.channels(of: group).map(\.name) == ["general", "forum", "calendar", "wiki"])
        #expect(await priya.invite("sam", as: .guest, to: group) == false)
        #expect(await priya.addChannel("random", to: group) == false)
        #expect(rooms.rooms.count == 6)
    }

    @Test func removalChecksEveryRoomAndSaysWhatsLeft() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let room = try #require(await model.create(name: "Studio", template: .workplace, showStatus: false))
        #expect(try await model.invite("priya", as: .member, to: #require(model.group(room))))
        let group = try #require(model.group(room))
        let stuck = group.channels[1].room
        rooms.failKick = [stuck]
        let priya = try #require(group.members.first { $0.username == "priya" })
        #expect(await model.remove(priya, from: group) == false)
        #expect(model.unfinishedRemovals[room]?["priya"] == ["random"])
        #expect(rooms.rooms[room]?.invited.contains("priya") == true)
        rooms.failKick = []
        #expect(try await model.remove(priya, from: #require(model.group(room))))
        #expect(model.unfinishedRemovals[room] == nil)
        #expect(rooms.rooms[room]?.invited.contains("priya") == false)
        #expect(rooms.rooms[stuck]?.invited.contains("priya") == false)
    }

    @Test func aChannelThatWontLetGoKeepsYouInTheGroup() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Club", template: .club, showStatus: false))
        #expect(try await owner.invite("priya", as: .member, to: #require(owner.group(room))))
        rooms.me = "priya"
        try await rooms.accept(room)
        let priya = GroupsModel(rooms: rooms)
        await priya.load()
        let group = try #require(priya.group(room))
        rooms.failLeave = [group.channels[0].room]
        #expect(await priya.leave(group) == false)
        #expect(rooms.membership(in: room) == .joined)
        #expect(priya.notice?.contains("#chat") == true)
    }

    @Test func removalCountsChannelsYouCantReach() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let room = try #require(await model.create(name: "Studio", template: .workplace, showStatus: false))
        #expect(try await model.invite("priya", as: .member, to: #require(model.group(room))))
        let group = try #require(model.group(room))
        let gone = group.channels[0].room
        rooms.rooms[gone]!.joined.remove("mckay")
        await model.load()
        let priya = try #require(model.group(room)?.members.first { $0.username == "priya" })
        #expect(try await model.remove(priya, from: #require(model.group(room))) == false)
        #expect(model.unfinishedRemovals[room]?["priya"] == ["general"])
    }

    @Test func leavingLeavesOnlyBoundChannels() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Club", template: .empty, showStatus: false))
        #expect(try await owner.invite("priya", as: .member, to: #require(owner.group(room))))
        // Another owner's channel room Priya is in, which an admin lists in this group.
        rooms.me = "eve"
        let unrelated = try await rooms.create(.channel, inviting: [:])
        rooms.rooms[unrelated]!.joined.insert("priya")
        rooms.me = "mckay"
        try await rooms.post(GroupPost.channel(unrelated, name: "unrelated", order: 9).encoded(), to: room)
        rooms.me = "priya"
        try await rooms.accept(room)
        let priya = GroupsModel(rooms: rooms)
        await priya.load()
        let group = try #require(priya.group(room))
        let bound = try #require(priya.channels(of: group).first)
        #expect(await priya.leave(group))
        #expect(rooms.membership(in: bound.room) == .left)
        #expect(rooms.membership(in: unrelated) == .joined)
        #expect(rooms.membership(in: room) == .left)
    }

    @Test func aChannelMadeBySomeoneElseCantBindToTheGroup() async throws {
        let history = SharedRoomHistory(events: [
            .roles(["eve": 100, "mckay": 75]),
            .post(id: "1", sender: "eve", date: .now, body: try GroupPost.binding(to: "!g:totality").encoded()),
        ], members: [], isEncrypted: true)
        #expect(Group.binding(history, to: "!g:totality", owner: "mckay") == .notBound)
        #expect(Group.binding(history, to: "!g:totality", owner: "eve") == .bound)
    }

    @Test func aChannelsFirstBindingSettlesItsGroup() throws {
        let history = SharedRoomHistory(events: [
            .roles(["mckay": 100, "sam": 75]),
            .post(id: "1", sender: "mckay", date: .now, body: try GroupPost.binding(to: "!a:totality").encoded()),
            .post(id: "2", sender: "sam", date: .now, body: try GroupPost.binding(to: "!b:totality").encoded()),
        ], members: [], isEncrypted: true)
        #expect(Group.binding(history, to: "!a:totality", owner: "mckay") == .bound)
        #expect(Group.binding(history, to: "!b:totality", owner: "mckay") == .notBound)
    }

    @Test func removalStillCleansARetiredChannel() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let room = try #require(await model.create(name: "Studio", template: .workplace, showStatus: false))
        #expect(try await model.invite("priya", as: .member, to: #require(model.group(room))))
        let random = try #require(model.group(room)?.channels.first { $0.name == "random" })
        try await rooms.post(GroupPost.channelRemoved(random.room).encoded(), to: room)
        await model.load()
        let group = try #require(model.group(room))
        #expect(group.channels.map(\.name) == ["general", "forum", "calendar", "wiki", "admin-wiki"])
        #expect(group.retired.map(\.name) == ["random"])
        let priya = try #require(group.members.first { $0.username == "priya" })
        #expect(await model.remove(priya, from: group))
        #expect(rooms.rooms[random.room]?.invited.contains("priya") == false)
    }

    @Test func decliningAGroupDeclinesItsChannels() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Club", template: .club, showStatus: false))
        #expect(try await owner.invite("priya", as: .member, to: #require(owner.group(room))))
        let channels = try #require(owner.group(room)).channels
        rooms.me = "priya"
        let priya = GroupsModel(rooms: rooms)
        await priya.load()
        let invite = try #require(priya.invites.first)
        await priya.decline(invite)
        #expect(rooms.membership(in: room) == .left)
        for channel in channels { #expect(rooms.membership(in: channel.room) == .left) }
    }

    @Test func whatOthersPostShowsWhileTheGroupIsOpen() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        owner.catchUpDelay = .zero
        let room = try #require(await owner.create(name: "Trail Crew", template: .workplace, showStatus: false))
        let group = try #require(owner.group(room))
        let calendar = try #require(owner.channels(of: group).first { $0.kind == .calendar })
        let chat = try #require(owner.channels(of: group).first { $0.kind == .text })
        func settled(after change: () -> Void) async -> Bool {
            let before = owner.forumRevision
            change()
            for _ in 0..<200 where owner.forumRevision == before { try? await Task.sleep(for: .milliseconds(5)) }
            return owner.forumRevision != before
        }

        // Nobody is looking, so nothing is read until the group opens.
        #expect(await !settled { owner.posted(in: calendar.room) })
        #expect(await settled { owner.appeared() })
        #expect(await settled { owner.posted(in: calendar.room) })
        // Chat channels keep themselves up to date, and other rooms aren't this group's.
        #expect(await !settled { owner.posted(in: chat.room) })
        #expect(await !settled { owner.posted(in: "!elsewhere:totality") })
    }

    /// Found on two real phones: every invited member has a gap, since nobody can read what came before them.
    @Test(arguments: [GroupRole.member, .admin])
    func someoneInvitedLaterJoinsFullyWithoutReadingEarlierPosts(_ role: GroupRole) async throws {
        let rooms = FakeRooms()
        rooms.hidesEarlierPosts = true
        rooms.tellsInviteRole = true
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Trail Crew", template: .workplace, showStatus: false))
        #expect(await owner.invite("priya", as: role, to: try #require(owner.group(room))))

        rooms.me = "priya"
        let priya = GroupsModel(rooms: rooms)
        await priya.load()
        await priya.accept(try #require(priya.invites.first))
        let group = try #require(priya.group(room))
        #expect(group.hasUnreadable, "the fake server let a newcomer read earlier posts")
        #expect(priya.invites.isEmpty, "joining finished")
        #expect(priya.channelState(in: group) == .ready)
        #expect(!priya.channels(of: group).isEmpty)
        #expect(priya.canCreateDocs(in: group) == (role == .admin))
        guard role == .admin else { return }
        // An admin who came later can still run the group.
        let general = try #require(priya.channels(of: group).first { $0.kind == .text })
        #expect(await priya.renameChannel(general, to: "trailhead", in: group))
        #expect(await priya.invite("jordan", as: .member, to: try #require(priya.group(room))))
        rooms.me = "jordan"
        let jordan = GroupsModel(rooms: rooms)
        await jordan.load()
        await jordan.accept(try #require(jordan.invites.first))
        let seen = try #require(jordan.group(room))
        #expect(jordan.invites.isEmpty)
        #expect(jordan.channelState(in: seen) == .ready)
        #expect(jordan.channels(of: seen).contains { $0.name == "trailhead" })
    }

    @Test func aSnapshotRelistsChannelsAfterAGap() throws {
        let snapshot = GroupPost(kind: .snapshot, name: "Club", template: .club, showStatus: false, entries: [
            .init(room: "!a:totality", name: "chat", order: 0, retired: false),
            .init(room: "!b:totality", name: "old", order: 1, retired: true),
        ])
        let history = SharedRoomHistory(events: [
            .roles(["mckay": 100, "sam": 75, "priya": 50]),
            .unreadable(id: "0", sender: "mckay", date: .now),
            .post(id: "1", sender: "sam", date: .now, body: try snapshot.encoded()),
            .post(id: "2", sender: "priya", date: .now, body: try GroupPost.channelRemoved("!a:totality").encoded()),
        ], members: [], isEncrypted: true)
        // A late joiner can't read early posts. The admin's snapshot lists what they can open;
        // Matrix membership, not this listing, decides access. Only the owner can retire, and a
        // gap still blocks anything destructive.
        let group = try #require(Group.reading(history, room: "!g:totality"))
        #expect(group.hasUnreadable)
        #expect(!group.listingIncomplete)
        #expect(group.channels.map(\.name) == ["chat"])
        #expect(group.retired.isEmpty)
    }

    @Test func aSnapshotNeverUndoesWhatThisPhoneAlreadyRead() throws {
        let stale = GroupPost(kind: .snapshot, name: "Old name", template: .club, showStatus: false, entries: [
            .init(room: "!a:totality", name: "chat", order: 0, retired: false),
        ])
        let history = SharedRoomHistory(events: [
            .roles(["mckay": 100, "sam": 75]),
            .post(id: "1", sender: "mckay", date: .now, body: try GroupPost.group(name: "New name", template: .club, showStatus: false).encoded()),
            .post(id: "2", sender: "mckay", date: .now, body: try GroupPost.channel("!a:totality", name: "renamed", order: 0).encoded()),
            .post(id: "3", sender: "mckay", date: .now, body: try GroupPost.channel("!b:totality", name: "added", order: 1).encoded()),
            .post(id: "4", sender: "sam", date: .now, body: try stale.encoded()),
        ], members: [], isEncrypted: true)
        let group = try #require(Group.reading(history, room: "!g:totality"))
        #expect(group.name == "New name")
        #expect(group.channels.map(\.name) == ["renamed", "added"])
    }

    @Test func aCutShortChannelHistoryIsUnknownNotUnrelated() throws {
        var history = SharedRoomHistory(events: [.roles(["mckay": 100])], members: [], isEncrypted: true)
        history.reachedStart = false
        #expect(Group.binding(history, to: "!g:totality", owner: "mckay") == .unknown)
    }

    @Test func newChannelsKeepAdminsAsAdmins() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let room = try #require(await model.create(name: "Studio", template: .empty, showStatus: false))
        #expect(try await model.invite("sam", as: .admin, to: #require(model.group(room))))
        #expect(try await model.addChannel("launch", to: #require(model.group(room))))
        let launch = try #require(model.group(room)?.channels.first { $0.name == "launch" })
        #expect(try await rooms.members(of: launch.room).first { $0.username == "sam" }?.level == GroupRole.admin.rawValue)
    }

    @Test func aRoleChangeForSomeoneWhoLeftStops() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let room = try #require(await model.create(name: "Club", template: .club, showStatus: false))
        #expect(try await model.invite("priya", as: .member, to: #require(model.group(room))))
        let group = try #require(model.group(room))
        let priya = try #require(group.members.first { $0.username == "priya" })
        rooms.rooms[room]!.invited.remove("priya")
        #expect(await model.setRole(.admin, for: priya, in: group) == false)
        for channel in group.channels where channel.kind != .adminWiki { #expect(rooms.rooms[channel.room]?.levels["priya"] == GroupRole.member.rawValue) }
    }

    @Test func theOwnerCantLeave() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let room = try #require(await model.create(name: "Mine", template: .empty, showStatus: false))
        #expect(try await model.leave(#require(model.group(room))) == false)
        #expect(model.group(room) != nil)
    }

    @Test func leavingLeavesEveryChannel() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Club", template: .club, showStatus: false))
        #expect(try await owner.invite("priya", as: .member, to: #require(owner.group(room))))
        rooms.me = "priya"
        try await rooms.accept(room)
        let priya = GroupsModel(rooms: rooms)
        await priya.load()
        let group = try #require(priya.group(room))
        #expect(await priya.leave(group))
        #expect(priya.groups.isEmpty)
        for channel in group.channels { #expect(rooms.membership(in: channel.room) == .left) }
    }

    @Test func aChannelInviteTheGroupDoesntListIsIgnored() async throws {
        let rooms = FakeRooms(me: "sam")
        let stray = try await rooms.create(.channel, inviting: [:])
        rooms.rooms[stray]!.creator = "eve"
        rooms.rooms[stray]!.joined = ["eve"]
        rooms.rooms[stray]!.invited = ["mckay"]
        rooms.me = "mckay"
        let model = GroupsModel(rooms: rooms)
        await model.load()
        #expect(rooms.membership(in: stray) == .invited)
    }

    @Test func unavailableSaysWhy() async {
        let rooms = FakeRooms()
        rooms.unavailableReason = "Open Messages to connect."
        let model = GroupsModel(rooms: rooms)
        await model.load()
        #expect(model.phase == .unavailable("Open Messages to connect."))
    }
}

@MainActor
@Suite struct GroupDeleteTests {
    @Test func theOwnerDeletesAGroupAndEveryoneIsRemovedFromEveryRoom() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let room = try #require(await model.create(name: "Studio", template: .club, showStatus: false))
        #expect(try await model.invite("priya", as: .member, to: #require(model.group(room))))
        #expect(try await model.invite("sam", as: .admin, to: #require(model.group(room))))
        rooms.rooms[room]?.invited.remove("priya")
        rooms.rooms[room]?.joined.insert("priya")
        await model.load()
        let group = try #require(model.group(room))
        let all = [room] + group.channels.map(\.room)
        #expect(await model.deleteGroup(group))
        for id in all {
            #expect(rooms.rooms[id]?.joined.contains("priya") != true)
            #expect(rooms.rooms[id]?.invited.isEmpty == true)
            #expect(rooms.rooms[id]?.joined.contains("mckay") != true)
        }
        #expect(model.group(room) == nil)
        #expect(model.deletionProgress == nil)
    }

    @Test func onlyTheOwnerCanDelete() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio", template: .club, showStatus: false))
        #expect(try await owner.invite("sam", as: .admin, to: #require(owner.group(room))))
        rooms.me = "sam"
        try await rooms.accept(room)
        let admin = GroupsModel(rooms: rooms)
        await admin.load()
        #expect(await admin.deleteGroup(try #require(admin.group(room))) == false)
        #expect(admin.notice?.contains("Only the owner") == true)
        #expect(rooms.rooms[room]?.joined.contains("sam") == true)
    }

    @Test func aDeletionThatStopsNamesTheRoomAndKeepsTheGroupRoom() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let room = try #require(await model.create(name: "Studio", template: .club, showStatus: false))
        #expect(try await model.invite("priya", as: .member, to: #require(model.group(room))))
        rooms.rooms[room]?.invited.remove("priya")
        rooms.rooms[room]?.joined.insert("priya")
        await model.load()
        let group = try #require(model.group(room))
        rooms.ignoreKick.insert("priya")
        #expect(await model.deleteGroup(group) == false)
        #expect(model.unfinishedGroupDeletions[room]?.isEmpty == false)
        #expect(rooms.rooms[room]?.joined.contains("mckay") == true)
        #expect(rooms.rooms[room]?.joined.contains("priya") == true)
        rooms.ignoreKick.remove("priya")
        #expect(await model.deleteGroup(try #require(model.group(room))))
        #expect(model.unfinishedGroupDeletions[room] == nil)
        #expect(rooms.rooms[room]?.joined.contains("priya") == false)
    }
}

@MainActor
@Suite struct GroupDeleteEdgeTests {
    @Test func aChannelTheOwnerHasntJoinedStopsTheDeletion() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let room = try #require(await model.create(name: "Studio", template: .club, showStatus: false))
        #expect(try await model.invite("priya", as: .member, to: #require(model.group(room))))
        let channel = try #require(model.group(room)?.channels.first { $0.kind == .text })
        rooms.rooms[channel.room]?.joined.remove("mckay")
        let fresh = GroupsModel(rooms: rooms)
        await fresh.load()
        #expect(await fresh.deleteGroup(try #require(fresh.group(room))) == false)
        #expect(fresh.unfinishedGroupDeletions[room]?.isEmpty == false)
        #expect(rooms.rooms[room]?.invited.contains("priya") == true)
    }

    @Test func aFailedLeaveIsReportedNotHidden() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let room = try #require(await model.create(name: "Studio", template: .club, showStatus: false))
        rooms.failLeave.insert(room)
        #expect(await model.deleteGroup(try #require(model.group(room))) == false)
        #expect(model.unfinishedGroupDeletions[room] == ["Studio"])
        rooms.failLeave.remove(room)
        #expect(await model.deleteGroup(try #require(model.group(room))))
    }
}
