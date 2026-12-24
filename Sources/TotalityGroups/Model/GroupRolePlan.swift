import Foundation
import TotalityCore

/// One change to a room's power levels, sent as a single event so a room is never left half changed.
public struct RoomLevelChange: Equatable, Sendable {
    /// New levels by handle.
    public var users: [String: Int] = [:]
    public var eventsDefault: Int?
    public var invite: Int?
    public var kick: Int?

    public init(users: [String: Int] = [:], eventsDefault: Int? = nil, invite: Int? = nil, kick: Int? = nil) {
        self.users = users
        self.eventsDefault = eventsDefault
        self.invite = invite
        self.kick = kick
    }

    public var isEmpty: Bool { users.isEmpty && eventsDefault == nil && invite == nil && kick == nil }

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
    /// Someone who left was an admin, and only the owner can clear that.
    var needsOwner = false

    var isEmpty: Bool { change.isEmpty && remove.isEmpty && add.isEmpty && !needsOwner }
    /// Everyone it's about, for saying who isn't done.
    var people: [String] { Set(remove).union(add.keys).union(change.users.keys).sorted() }

    /// Levels as the room has them, by handle, for everyone joined or invited.
    typealias Occupants = [String: Int]

    private mutating func set(_ handle: String, to level: Int, from now: Int, below mine: Int) {
        if now != level, now < mine { change.users[handle] = level }
    }

    /// The group's own room: who may invite and remove, and each person's level.
    static func groupRoom(_ roster: [GroupMember], levels: Occupants, rules: RoomPowerSettings, roles: GroupRoles, mine: Int) -> Self {
        var plan = Self()
        for person in roster where person.role < .admin {
            let handle = person.username.lowercased(), now = levels[handle] ?? 0
            if let role = roles.role(roles.assigned[handle]) {
                // Given a role while still a Guest or just invited: the level follows.
                plan.set(handle, to: role.groupLevel, from: now, below: mine)
            } else if now > GroupRole.member.rawValue {
                plan.set(handle, to: GroupRole.member.rawValue, from: now, below: mine)
            } else if now == 0, let invite = roles.invited.first(where: { $0.username == handle }) {
                let level: Int = switch invite.joinAs {
                case .guest: GroupRole.guest.rawValue
                case .member: GroupRole.member.rawValue
                case .role(let id): roles.role(id)?.groupLevel ?? GroupRole.guest.rawValue
                }
                plan.set(handle, to: level, from: now, below: mine)
            }
        }
        // The room remembers a level after someone's gone, and an invitation from a custom role can't set one, so
        // an admin who left would come back as an admin. Nobody but admins may invite until that's cleared.
        let known = Set(roster.map { $0.username.lowercased() })
        let gone = rules.users.filter { $0.value > 0 && $0.value < GroupRole.owner.rawValue && !known.contains($0.key.lowercased()) }
        for (user, level) in gone { plan.set(user.lowercased(), to: 0, from: level, below: mine) }
        plan.needsOwner = gone.contains { $0.value >= mine }
        let invites = roles.list.contains { $0.people != .neither }, removes = roles.list.contains { $0.people == .inviteAndRemove }
        let invite = invites && !plan.needsOwner ? GroupCustomRole.inviteLevel : GroupRole.manageLevel
        let kick = removes ? GroupCustomRole.removeLevel : GroupRole.manageLevel
        if rules.invite != invite { plan.change.invite = invite }
        if rules.kick != kick { plan.change.kick = kick }
        return plan
    }

    /// A channel, forum, calendar or wiki. Members, Guests and admins are left as they are.
    static func channel(
        _ room: String, roster: [GroupMember], occupants: Occupants, rules: RoomPowerSettings, roles: GroupRoles, mine: Int
    ) -> Self {
        var plan = Self()
        let known = Set(roster.map { $0.username.lowercased() })
        for person in roster where person.role == .member {
            let handle = person.username.lowercased()
            if let role = person.customRole {
                guard let level = role.level(inChannel: room) else {
                    if let now = occupants[handle], now < mine { plan.remove.append(handle) }
                    continue
                }
                if let now = occupants[handle] { plan.set(handle, to: level, from: now, below: mine) } else { plan.add[handle] = level }
            } else if let now = occupants[handle] {
                plan.set(handle, to: GroupRole.member.rawValue, from: now, below: mine)
            } else if roles.invited.contains(where: { $0.username == handle }) {
                plan.add[handle] = GroupRole.member.rawValue
            }
        }
        plan.remove += occupants.filter { !known.contains($0.key) && roles.removed[$0.key] != nil && $0.value < mine }.map(\.key)
        plan.remove.sort()
        // Everyone who may post is at a Guest's level or above, so this stops readers and nobody else.
        let post = roles.list.isEmpty ? 0 : GroupCustomRole.postLevel
        let kick = roles.list.contains { $0.people == .inviteAndRemove } ? GroupCustomRole.removeLevel : GroupRole.manageLevel
        if rules.eventsDefault != post { plan.change.eventsDefault = post }
        if rules.kick != kick { plan.change.kick = kick }
        return plan
    }

    /// A doc's room. Its rules never change, and only the owner's phone may change a level in it. `grants` is
    /// the doc's own list when it has one; without one it can't be read, so only removed people are looked at.
    static func doc(
        _ doc: GroupDoc, roster: [GroupMember], occupants: Occupants, grants: GroupDocGrants?, docDefault: GroupDocAccess,
        roles: GroupRoles, mine: Int
    ) -> Self {
        var plan = Self()
        let known = Set(roster.map { $0.username.lowercased() })
        for person in roster where person.role == .member && !(doc.restricted && grants == nil) && !doc.pool {
            let handle = person.username.lowercased()
            let level: Int?
            if doc.restricted {
                // Someone without a custom role keeps what the doc's own list gave them.
                guard person.customRole != nil || grants?.userGrants[handle] != nil || occupants[handle] != nil else { continue }
                level = grants?.expectedLevel(for: person)
            } else if let role = person.customRole {
                level = role.level(inDoc: doc.room)
            } else {
                guard occupants[handle] != nil || roles.invited.contains(where: { $0.username == handle }) else { continue }
                level = docDefault.powerLevel
            }
            if let level {
                if let now = occupants[handle] { plan.set(handle, to: level, from: now, below: mine) } else { plan.add[handle] = level }
            } else if let now = occupants[handle], now < mine {
                plan.remove.append(handle)
            }
        }
        plan.remove += occupants.filter { !known.contains($0.key) && roles.removed[$0.key] != nil && $0.value < mine }.map(\.key)
        plan.remove.sort()
        return plan
    }
}

/// How far a change to a group's roles has got, for the Roles page.
public struct GroupRoleWork: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case changing(done: Int, total: Int)
        case failed(String)
        /// Only the owner's phone can change a level in a doc.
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
