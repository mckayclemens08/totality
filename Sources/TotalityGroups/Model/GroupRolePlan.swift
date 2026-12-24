import Foundation
import TotalityCore

/// One change to a room's power levels, sent as a single event so a room is never left half changed.
public struct RoomLevelChange: Equatable, Sendable {
    /// New levels by handle.
    public var users: [String: Int] = [:]
    public var eventsDefault: Int?
    public var invite: Int?
    public var kick: Int?
    /// What deleting someone else's post takes. Raised only while a group is handed over.
    public var redact: Int?

    public init(users: [String: Int] = [:], eventsDefault: Int? = nil, invite: Int? = nil, kick: Int? = nil, redact: Int? = nil) {
        self.users = users
        self.eventsDefault = eventsDefault
        self.invite = invite
        self.kick = kick
        self.redact = redact
    }

    public var isEmpty: Bool { users.isEmpty && eventsDefault == nil && invite == nil && kick == nil && redact == nil }

    /// The room's `m.room.power_levels` with this change made and everything else kept. `creators` never
    /// appear in it: in room version 12 the server refuses levels that name them. Nobody is raised above Admin.
    public func applied(to data: Data, creators: Set<String>, userID: (String) -> String) throws -> Data {
        guard var levels = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw SharedRoomError.notAllowed }
        var people = levels["users"] as? [String: Any] ?? [:]
        for (handle, level) in users {
            let id = userID(handle)
            guard !creators.contains(id) else { throw SharedRoomError.notAllowed }
            people[id] = min(level, GroupRole.admin.rawValue)
        }
        for creator in creators { people[creator] = nil }
        levels["users"] = people
        if let eventsDefault { levels["events_default"] = eventsDefault }
        if let invite { levels["invite"] = invite }
        if let kick { levels["kick"] = kick }
        if let redact { levels["redact"] = redact }
        return try JSONSerialization.data(withJSONObject: levels)
    }
}

/// What one room needs for the group's custom roles to be true there. The posted roles say how things should
/// be and the room says how they are, so whichever phone looks next can finish what another one started.
struct GroupRolePlan: Equatable {
    var change = RoomLevelChange()
    /// People to take out.
    var remove: [String] = []
    /// People to ask in, with their level.
    var add: [String: Int] = [:]
    /// People with too much, whose level only the owner's phone can change.
    var stuck: [String] = []
    /// Whether anyone gets more than they have, so the roles are looked at again first.
    var opens = false

    /// Nothing for this phone to do. The room is right only if nobody is stuck either.
    var isEmpty: Bool { change.isEmpty && remove.isEmpty && add.isEmpty }
    var isSettled: Bool { isEmpty && stuck.isEmpty }
    /// Everyone it's about, for saying who isn't done.
    var people: [String] { Set(remove + stuck).union(add.keys).union(change.users.keys).sorted() }

    /// Levels as the room has them, by handle, for everyone joined or invited.
    typealias Occupants = [String: Int]

    private mutating func set(_ handle: String, to level: Int, from now: Int, below mine: Int) {
        guard now != level else { return }
        guard now < mine else { stuck.append(handle); return }
        change.users[handle] = level
        if level > now { opens = true }
    }

    private mutating func takeOut(_ handle: String, from now: Int?, below mine: Int) {
        guard let now else { return }
        if now < mine { remove.append(handle) } else { stuck.append(handle) }
    }

    private mutating func ask(_ handle: String, at level: Int) {
        add[handle] = level
        opens = true
    }

    /// Takes out people who left the group, once someone with a custom role removed them.
    private mutating func clear(_ occupants: Occupants, roster: [GroupMember], roles: GroupRoles, mine: Int) {
        let known = Set(roster.map { $0.username.lowercased() })
        for (handle, now) in occupants where !known.contains(handle) && roles.removed[handle] != nil { takeOut(handle, from: now, below: mine) }
        remove.sort()
    }

    /// The group's own room: who may remove people, and each person's level.
    static func groupRoom(_ roster: [GroupMember], levels: Occupants, rules: RoomPowerSettings, roles: GroupRoles, mine: Int) -> Self {
        var plan = Self()
        for person in roster where person.role < .admin {
            let handle = person.username.lowercased(), now = levels[handle] ?? 0
            // Someone leaving, or becoming a Guest, keeps their level until every other room has let them go.
            if roles.isLeaving(handle) { continue }
            if let role = roles.role(roles.assigned[handle]) {
                // Given a role while still a Guest or just invited: the level follows.
                plan.set(handle, to: role.groupLevel, from: now, below: mine)
            } else if now > GroupRole.member.rawValue {
                plan.set(handle, to: GroupRole.member.rawValue, from: now, below: mine)
            }
        }
        // The room remembers a level after someone's gone. Nobody comes back with it.
        let known = Set(roster.map { $0.username.lowercased() })
        for (user, level) in rules.users where level > 0 && level < GroupRole.owner.rawValue {
            let handle = user.lowercased()
            if !known.contains(handle), roles.adding[handle] == nil, level < mine { plan.set(handle, to: 0, from: level, below: mine) }
        }
        let kick = roles.list.contains { $0.people == .inviteAndRemove } ? GroupCustomRole.removeLevel : GroupRole.manageLevel
        if rules.invite != GroupRole.manageLevel { plan.change.invite = GroupRole.manageLevel }
        if rules.kick != kick { plan.change.kick = kick }
        return plan
    }

    /// The level someone below Admin has in a channel, forum, calendar or wiki, or nil if they aren't in it. The
    /// one answer for settling roles, invite links and anything else that puts a person in a channel.
    static func channelLevel(_ role: GroupCustomRole?, in room: String) -> Int? {
        guard let role else { return GroupRole.member.rawValue }
        return role.level(inChannel: room)
    }

    /// A channel, forum, calendar or wiki. Members, Guests and admins are left as they are.
    static func channel(
        _ room: String, roster: [GroupMember], occupants: Occupants, rules: RoomPowerSettings, roles: GroupRoles, mine: Int
    ) -> Self {
        var plan = Self()
        for person in roster where person.role == .member {
            let handle = person.username.lowercased(), now = occupants[handle]
            guard !roles.isLeaving(handle), let level = channelLevel(person.customRole, in: room) else {
                plan.takeOut(handle, from: now, below: mine)
                continue
            }
            if let now { plan.set(handle, to: level, from: now, below: mine) }
            else if person.customRole != nil || roles.adding[handle] != nil { plan.ask(handle, at: level) }
        }
        plan.clear(occupants, roster: roster, roles: roles, mine: mine)
        // Everyone who may post is at a Guest's level or above, so this stops readers and nobody else.
        let post = roles.list.isEmpty ? 0 : GroupCustomRole.postLevel
        let kick = roles.list.contains { $0.people == .inviteAndRemove } ? GroupCustomRole.removeLevel : GroupRole.manageLevel
        if rules.eventsDefault != post {
            plan.change.eventsDefault = post
            if post < rules.eventsDefault { plan.opens = true }
        }
        if rules.kick != kick { plan.change.kick = kick }
        return plan
    }

    /// A doc's room. Its rules never change, and only the owner's phone may change a level in it. `grants` is
    /// the doc's own list when it has one; without one it can't be read, so only removed people are looked at.
    static func doc(
        _ doc: GroupDoc, roster: [GroupMember], occupants: Occupants, grants: GroupDocGrants?, docDefault: GroupDocAccess,
        roles: GroupRoles, mine: Int, raises: (GroupMember) -> Bool = { _ in true }
    ) -> Self {
        var plan = Self()
        for person in roster where person.role == .member && !doc.pool {
            let handle = person.username.lowercased(), now = occupants[handle]
            if roles.isLeaving(handle) {
                plan.takeOut(handle, from: now, below: mine)
                continue
            }
            let level: Int?
            if doc.restricted {
                // Someone without a custom role keeps what the doc's own list gave them.
                guard let grants, person.customRole != nil || grants.userGrants[handle] != nil || now != nil else { continue }
                level = grants.expectedLevel(for: person)
            } else if let role = person.customRole {
                level = role.level(inDoc: doc.room)
            } else {
                guard now != nil || roles.adding[handle] != nil else { continue }
                level = docDefault.powerLevel
            }
            if let level {
                guard level <= now ?? -1 || raises(person) else { continue }
                if let now { plan.set(handle, to: level, from: now, below: mine) } else { plan.ask(handle, at: level) }
            } else {
                plan.takeOut(handle, from: now, below: mine)
            }
        }
        plan.clear(occupants, roster: roster, roles: roles, mine: mine)
        return plan
    }
}

/// How far a change to a group's roles has got, for the Roles page.
public struct GroupRoleWork: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case changing(done: Int, total: Int)
        case failed(String)
        /// Something only another phone can do or check.
        case waiting(String)
    }

    public var title: String
    public var phase: Phase
}

/// What someone gains and loses with another role, in words, from the group's own channel and doc names.
struct GroupRoleDifference: Equatable {
    var losesChannels: [String] = []
    var gainsChannels: [String] = []
    var losesPosting: [String] = []
    var gainsPosting: [String] = []
    var losesDocs: [String] = []
    var gainsDocs: [String] = []
    var lowersDocs = 0
    var raisesDocs = 0

    var isEmpty: Bool { self == Self() }
    var loses: Bool { !losesChannels.isEmpty || !losesPosting.isEmpty || !losesDocs.isEmpty || lowersDocs > 0 }

    init() {}

    init(
        channels: [(name: String, before: RoleChannelAccess, after: RoleChannelAccess)],
        docs: [(title: String, before: GroupDocAccess, after: GroupDocAccess)]
    ) {
        for channel in channels {
            if channel.after == .noAccess, channel.before != .noAccess { losesChannels.append(channel.name) }
            else if channel.before == .noAccess, channel.after != .noAccess { gainsChannels.append(channel.name) }
            else if channel.after < channel.before { losesPosting.append(channel.name) }
            else if channel.after > channel.before { gainsPosting.append(channel.name) }
        }
        for doc in docs {
            if doc.after == .noAccess, doc.before != .noAccess { losesDocs.append(doc.title) }
            else if doc.before == .noAccess, doc.after != .noAccess { gainsDocs.append(doc.title) }
            else if doc.after < doc.before { lowersDocs += 1 }
            else if doc.after > doc.before { raisesDocs += 1 }
        }
    }

    /// "@leo loses #budget and can no longer post in #gear. What’s already on their phone may stay there."
    func sentence(for who: String, several: Bool = false) -> String {
        var parts: [String] = []
        func named(_ names: [String]) -> String {
            guard names.count > 3 else { return names.formatted(.list(type: .and)) }
            return (names.prefix(2) + ["\(names.count - 2) more"]).formatted(.list(type: .and))
        }
        let lost = losesChannels + losesDocs, gained = gainsChannels + gainsDocs
        if !lost.isEmpty { parts.append("\(several ? "lose" : "loses") \(named(lost))") }
        if !losesPosting.isEmpty { parts.append("can no longer post in \(named(losesPosting))") }
        if lowersDocs > 0 { parts.append("can do less in \(lowersDocs) \(lowersDocs == 1 ? "doc" : "docs")") }
        if !gained.isEmpty { parts.append("can open \(named(gained))") }
        if !gainsPosting.isEmpty { parts.append("can post in \(named(gainsPosting))") }
        if raisesDocs > 0 { parts.append("can do more in \(raisesDocs) \(raisesDocs == 1 ? "doc" : "docs")") }
        guard !parts.isEmpty else { return "" }
        return "\(who) \(parts.formatted(.list(type: .and)))."
            + (loses ? " What’s already on their \(several ? "phones" : "phone") may stay there." : "")
    }
}
