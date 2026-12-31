import Foundation
import TotalityCore

/// What a custom role may do in a channel. The server enforces all three (docs/groups-roles-design.md).
public enum RoleChannelAccess: String, Codable, Hashable, Sendable, CaseIterable, Comparable {
    case noAccess, read, post

    private var rank: Int { Self.allCases.firstIndex(of: self)! }
    public static func < (a: Self, b: Self) -> Bool { a.rank < b.rank }

    public var name: String {
        switch self {
        case .noAccess: "No access"
        case .read: "Read"
        case .post: "Post"
        }
    }
}

/// What a custom role may do with people. There's no removing without inviting.
public enum RolePeopleAccess: String, Codable, Hashable, Sendable, CaseIterable {
    case neither, invite, inviteAndRemove

    public var name: String {
        switch self {
        case .neither: "Neither"
        case .invite: "Invite"
        case .inviteAndRemove: "Invite and remove"
        }
    }
}

/// The role someone gets when a person with a custom role invites them. Never Admin.
public enum RoleJoin: Hashable, Sendable, Codable {
    case guest, member, role(UUID)

    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "guest": self = .guest
        case "member": self = .member
        default:
            guard let id = UUID(uuidString: raw) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Bad role"))
            }
            self = .role(id)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .guest: try container.encode("guest")
        case .member: try container.encode("member")
        case .role(let id): try container.encode(id.uuidString)
        }
    }
}

/// A role the owner or an admin made. It never holds more than an Admin does: roles, group settings, who can
/// open a doc and the admin wiki stay with admins and the owner.
public struct GroupCustomRole: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public var name: String
    /// Every channel, new ones too, except the ones listed.
    public var channels: RoleChannelAccess
    public var channelExceptions: [String: RoleChannelAccess]
    /// Every doc that follows the group, new ones too, except the ones listed. A doc with its own access list
    /// keeps this role's level there (`GroupDocGrants.customRoles`), and leaves the role out until it's added.
    public var docs: GroupDocAccess
    public var docExceptions: [String: GroupDocAccess]
    public var people: RolePeopleAccess
    public var joinAs: RoleJoin
    public var addsChannels: Bool

    public init(
        id: UUID = UUID(), name: String, channels: RoleChannelAccess = .post, channelExceptions: [String: RoleChannelAccess] = [:],
        docs: GroupDocAccess = .edit, docExceptions: [String: GroupDocAccess] = [:], people: RolePeopleAccess = .neither,
        joinAs: RoleJoin = .member, addsChannels: Bool = false
    ) {
        self.id = id
        self.name = name
        self.channels = channels
        self.channelExceptions = channelExceptions
        self.docs = docs
        self.docExceptions = docExceptions
        self.people = people
        self.joinAs = joinAs
        self.addsChannels = addsChannels
    }

    /// A new role with what a built-in one can do.
    public init(name: String, startingFrom role: GroupRole, docDefault: GroupDocAccess) {
        switch role {
        case .guest: self.init(name: name, channels: .noAccess, docs: .noAccess)
        case .member: self.init(name: name, docs: docDefault)
        case .admin, .owner: self.init(name: name, people: .inviteAndRemove, addsChannels: true)
        }
    }

    public func access(toChannel room: String) -> RoleChannelAccess { channelExceptions[room] ?? channels }
    public func access(toDoc room: String) -> GroupDocAccess { docExceptions[room] ?? docs }

    // MARK: Power levels

    /// The one level between Member and Admin, for removing people. Inviting never has one: a room remembers the
    /// level of an admin who left, so only an admin's phone, which resets it first, sends an invitation. An app
    /// from before custom roles reads this as Member.
    static let removeLevel = 60
    static let readLevel = 0
    /// What posting in a channel needs once a group has custom roles. Guests are at it; readers are below it.
    /// Well under the 50 at which Messages and the server's guard take a room for a broadcast channel.
    static let postLevel = GroupRole.guest.rawValue

    var groupLevel: Int {
        people == .inviteAndRemove ? Self.removeLevel : GroupRole.member.rawValue
    }

    /// Nil means out of the room. Someone who only reads a channel can't remove people from it either: the
    /// server has one level for both, so an admin's phone finishes that.
    func level(inChannel room: String) -> Int? {
        switch access(toChannel: room) {
        case .noAccess: nil
        case .read: Self.readLevel
        case .post: people == .inviteAndRemove ? Self.removeLevel : GroupRole.member.rawValue
        }
    }

    func level(inDoc room: String) -> Int? { access(toDoc: room).powerLevel }

    // MARK: Checks

    static let exceptionLimit = 100

    var isValid: Bool {
        GroupNames.role(name) == name && channelExceptions.count <= Self.exceptionLimit && docExceptions.count <= Self.exceptionLimit
            && (channelExceptions.keys.allSatisfy(GroupNames.isRoomID) && docExceptions.keys.allSatisfy(GroupNames.isRoomID))
    }

    /// Without exceptions that say what the role says anyway, or that are about rooms the group no longer has.
    func tidied(for group: Group) -> Self {
        // One for a channel being made comes before the channel is listed, so only what was taken away goes.
        var role = self
        role.channelExceptions = channelExceptions.filter { !group.removedRooms.contains($0.key) && $0.value != channels }
        role.docExceptions = docExceptions.filter { !group.removedRooms.contains($0.key) && $0.value != docs }
        return role
    }
}

extension GroupNames {
    public static let roleLimit = 30

    /// A role's name trimmed, or nil if it's empty, too long or one of the built-in roles'.
    public static func role(_ typed: String) -> String? {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= roleLimit, !name.contains(where: \.isNewline),
              !GroupRole.allCases.contains(where: { $0.name.lowercased() == name.lowercased() }) else { return nil }
        return name
    }
}

/// A channel someone who can't make rooms asked for. The owner's phone makes it.
public struct GroupChannelRequest: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public let name: String
    /// Who asked, from the room, never from the post.
    public let by: String
    /// Each role's access, when an admin asked. Empty means every role's own default.
    public let access: [String: RoleChannelAccess]
}

/// Someone a person with a custom role asked to have invited. Only an admin's or the owner's phone does it.
extension GroupCustomRole {
    /// The line under a role's name on the Roles page.
    var summary: String? {
        var can: [String] = []
        if addsChannels { can.append("make channels") }
        if docs == .edit { can.append("edit docs") }
        if people != .neither { can.append(people == .invite ? "invite people" : "invite and remove people") }
        guard !can.isEmpty else { return nil }
        return "Can " + can.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
    }
}

public struct GroupRoleInvite: Codable, Hashable, Sendable {
    public let username: String
    public let by: String
    public let joinAs: RoleJoin
}

/// Someone whose channels and docs an admin's phone is still opening.
struct GroupRoleAdding: Codable, Hashable, Sendable {
    let joinAs: RoleJoin
    /// Invited because of a request. Otherwise they were in the group already.
    let isInvitation: Bool
    /// Their last membership event before the invitation. Once it's another one the invitation was used, so one
    /// they declined, or were removed after, is never sent again.
    let before: String?
}

/// What someone could do in docs until a change took it away. The doc's room keeps their old level until the
/// owner's phone is online, and this is how the others know it was once theirs.
struct GroupEarlierDocs: Codable, Hashable, Sendable {
    /// Nil for a plain Member, and for someone on their way out.
    let roleID: UUID?
    let docs: GroupDocAccess
    let exceptions: [String: GroupDocAccess]
    let isOut: Bool
    let until: Date
    /// When they were taken out, for an entry about that. Then it holds without the ones before it.
    var from: Date?
}

/// A group's custom roles and everything around them, replayed from the group room. Also what a snapshot
/// carries, so someone who joined later has all of it.
public struct GroupRoles: Codable, Hashable, Sendable {
    public private(set) var list: [GroupCustomRole] = []
    /// Who has which role, by lowercased handle. It counts only while the server has them at a Member's level
    /// or a little above it, so nobody gains anything from a post alone.
    public private(set) var assigned: [String: UUID] = [:]
    /// People whose phone said it understands custom roles.
    public private(set) var supports: Set<String> = []
    /// The last time an admin asked who does, and who answered since. An admin who joined later can't read the
    /// answers from before.
    private(set) var ask: UUID?
    private(set) var answered: Set<String> = []
    public private(set) var requests: [GroupChannelRequest] = []
    public private(set) var invited: [GroupRoleInvite] = []
    private(set) var adding: [String: GroupRoleAdding] = [:]
    /// People becoming Guests who still have a custom role until every room has let them go.
    private(set) var lowering: Set<String> = []
    /// People someone with a custom role removed, by handle, whose docs an admin's phone still has to clear.
    public private(set) var removed: [String: String] = [:]
    /// Goes up with every change to what someone may do.
    private(set) var revision = 0
    /// How many times each role was changed. An edit made from an older one counts for nothing.
    private(set) var versions: [UUID: Int] = [:]
    /// Deleted roles, which a late edit never brings back.
    private(set) var deleted: Set<UUID> = []
    /// The change each room was last found to match, and the change that last touched each person.
    private(set) var confirmed: [String: Int] = [:]
    private(set) var since: [String: Int] = [:]
    private(set) var earlier: [String: [GroupEarlierDocs]] = [:]
    /// Something about the roles couldn't be read on this device, so nothing is changed on their say-so.
    public private(set) var isIncomplete = false

    static let feature = "roles"
    static let limit = 20
    static let requestsEach = 20
    private static let earlierEach = 8

    enum CodingKeys: String, CodingKey {
        case list, assigned, supports, ask, answered, requests, invited, adding, lowering, removed
        case revision, versions, deleted, confirmed, since, earlier
    }

    public init() {}

    #if DEBUG
    /// Roles for the sample screens.
    init(sample list: [GroupCustomRole]) {
        self.list = list
        supports = ["mckay", "priya"]
    }
    #endif

    public func role(_ id: UUID?) -> GroupCustomRole? { id.flatMap { id in list.first { $0.id == id } } }

    /// The role in force for someone at `level` in the group room.
    public func role(of username: String, level: Int) -> GroupCustomRole? {
        guard (GroupRole.member.rawValue..<GroupRole.manageLevel).contains(level) else { return nil }
        return role(assigned[username.lowercased()])
    }

    /// Whether someone has a role, or an invitation that's to give it is under way. That invitation gives nothing by
    /// itself: see `adding`.
    func isGiven(_ id: UUID, to handle: String) -> Bool { assigned[handle] == id || adding[handle]?.joinAs == .role(id) }

    /// Whether the group has, or once had, a role of its own. Nothing about roles is done in one that hasn't.
    public var everExisted: Bool { !list.isEmpty || !deleted.isEmpty }

    /// Whether an admin's phone has found the room as the roles say since this person's access last changed.
    func isConfirmed(_ room: String, for username: String) -> Bool {
        confirmed[room].map { $0 >= since[username.lowercased()] ?? 0 } ?? false
    }

    /// On their way out of every channel and doc.
    func isLeaving(_ handle: String) -> Bool { lowering.contains(handle) || removed[handle] != nil }

    /// For the group's snapshot, which has to fit in one post.
    func forSnapshot() -> Self {
        var roles = self
        var kept = Self.earlierEach
        while kept > 0, let size = try? JSONEncoder().encode(roles.earlier).count, size > 12_000 {
            kept /= 2
            // When someone was out always stays, or what they wrote then would count again.
            roles.earlier = earlier.mapValues { all in all.enumerated().filter { $0.offset >= all.count - kept || $0.element.isOut }.map(\.element) }
                .filter { !$0.value.isEmpty }
        }
        return roles
    }

    /// The same roles for the rooms that follow this group's. What was still under way isn't in it: the new rooms are
    /// made as the roles say, and the new owner's phone checks them.
    func moved(to rooms: [String: String], people: Set<String>) -> Self {
        var roles = self
        for index in roles.list.indices {
            roles.list[index].channelExceptions = Self.moved(roles.list[index].channelExceptions, to: rooms)
            roles.list[index].docExceptions = Self.moved(roles.list[index].docExceptions, to: rooms)
        }
        roles.assigned = Dictionary(uniqueKeysWithValues: people.compactMap { handle in
            isLeaving(handle) ? nil : assigned[handle].map { (handle, $0) }
        })
        (roles.requests, roles.invited, roles.adding, roles.lowering, roles.removed) = ([], [], [:], [], [:])
        (roles.confirmed, roles.earlier) = ([:], [:])
        return roles
    }

    private static func moved<Access>(_ exceptions: [String: Access], to rooms: [String: String]) -> [String: Access] {
        Dictionary(exceptions.compactMap { old, access in rooms[old].map { ($0, access) } }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: Replay

    private static func level(_ username: String, in levels: [String: Int]) -> Int {
        let handle = username.lowercased()
        return levels[handle] ?? levels.first { $0.key.lowercased() == handle }?.value ?? 0
    }

    /// What someone below Admin may do now.
    private struct Standing: Equatable {
        var role: GroupCustomRole?
        var docDefault: GroupDocAccess
        var isOut: Bool

        func earlier(until date: Date) -> GroupEarlierDocs {
            GroupEarlierDocs(roleID: role?.id, docs: isOut ? .noAccess : role?.docs ?? docDefault,
                             exceptions: role?.docExceptions ?? [:], isOut: isOut, until: date)
        }
    }

    private func standing(_ handle: String, levels: [String: Int], docDefault: GroupDocAccess) -> Standing? {
        if removed[handle] != nil { return Standing(docDefault: .noAccess, isOut: true) }
        guard (GroupRole.member.rawValue..<GroupRole.manageLevel).contains(Self.level(handle, in: levels)) else { return nil }
        if lowering.contains(handle) { return Standing(docDefault: .noAccess, isOut: true) }
        return Standing(role: role(assigned[handle]), docDefault: docDefault, isOut: false)
    }

    private mutating func changed(_ handle: String, from old: Standing?, to new: Standing?, at date: Date) {
        guard old != new else { return }
        since[handle] = revision
        guard let old else {
            // A Guest's own access to a doc counted until they were taken out of the group.
            if new?.isOut == true { remember(GroupEarlierDocs(roleID: nil, docs: .edit, exceptions: [:], isOut: false, until: date), handle) }
            return
        }
        guard new.map({ $0.earlier(until: date) }) != old.earlier(until: date) else { return }
        var past = old.earlier(until: date)
        if past.isOut { past.from = earlier[handle]?.last?.until }
        remember(past, handle)
    }

    private mutating func remember(_ past: GroupEarlierDocs, _ handle: String) {
        let all = (earlier[handle] ?? []) + [past]
        earlier[handle] = all.enumerated().filter { $0.offset >= all.count - Self.earlierEach || $0.element.isOut }.map(\.element)
    }

    mutating func sawGap() { isIncomplete = true }

    /// Becoming an Admin or a Guest ends a custom role. `date` is that of the last post before it.
    mutating func levelsChanged(from old: [String: Int], to new: [String: Int], docDefault: GroupDocAccess = .edit, at date: Date = .distantPast) {
        for handle in assigned.keys {
            let before = Self.level(handle, in: old), after = Self.level(handle, in: new)
            if (after >= GroupRole.manageLevel && before < GroupRole.manageLevel)
                || (after < GroupRole.member.rawValue && before >= GroupRole.member.rawValue) {
                assigned[handle] = nil
                adding[handle] = nil
                lowering.remove(handle)
                revision += 1
                since[handle] = revision
            } else if before >= GroupRole.manageLevel, after < GroupRole.manageLevel {
                // An admin given a custom role is a plain Member in the docs for a moment.
                revision += 1
                changed(handle, from: Standing(docDefault: docDefault, isOut: false),
                        to: standing(handle, levels: new, docDefault: docDefault), at: date)
            } else if before < GroupRole.member.rawValue, after >= GroupRole.member.rawValue {
                // A role given to a Guest only starts now, so what was found right before doesn't cover it.
                revision += 1
                since[handle] = revision
            }
        }
    }

    /// What Members get in docs changed. Only people whose own access changed before need it remembered.
    mutating func docDefaultChanged(from old: GroupDocAccess, to new: GroupDocAccess, levels: [String: Int], at date: Date) {
        guard old != new else { return }
        for handle in earlier.keys {
            changed(handle, from: standing(handle, levels: levels, docDefault: old), to: standing(handle, levels: levels, docDefault: new), at: date)
        }
    }

    /// Whether `sender` may rename a channel with a post of their own.
    func renames(_ sender: String, levels: [String: Int]) -> Bool {
        role(of: sender, level: Self.level(sender, in: levels))?.addsChannels == true
    }

    mutating func finished(request id: UUID?) {
        if let id { requests.removeAll { $0.id == id } }
    }

    /// Applies one post about roles, if its sender was allowed to send it. Says whether it was about roles.
    mutating func take(_ post: GroupPost, from sender: String, levels: [String: Int], docDefault: GroupDocAccess = .edit, at date: Date = .now) -> Bool {
        let target = post.username.map(GroupsModel.handle)
        let watched = Set(assigned.keys).union([target].compactMap { $0 })
        let before = watched.map { ($0, standing($0, levels: levels, docDefault: docDefault)) }
        guard let changes = apply(post, from: sender, target: target, levels: levels) else { return false }
        if changes {
            revision += 1
            if let target { since[target] = revision }
        }
        for (handle, old) in before {
            changed(handle, from: old, to: standing(handle, levels: levels, docDefault: docDefault), at: date)
        }
        return true
    }

    /// Whether it changed what anyone may do. Nil when it isn't about roles.
    private mutating func apply(_ post: GroupPost, from sender: String, target: String?, levels: [String: Int]) -> Bool? {
        let senderLevel = Self.level(sender, in: levels)
        let manages = senderLevel >= GroupRole.manageLevel
        let own = role(of: sender, level: senderLevel)
        let by = sender.lowercased()
        switch post.kind {
        case .rolesAsked:
            guard manages, let id = post.requestID else { return false }
            ask = id
            answered = []
        case .supports:
            guard post.features?.contains(Self.feature) == true else { return false }
            supports.insert(by)
            answered.insert(by)
        case .role:
            guard manages, let role = post.role, !deleted.contains(role.id), post.version ?? 0 == versions[role.id] ?? 0 else { return false }
            if let index = list.firstIndex(where: { $0.id == role.id }) {
                list[index] = role
            } else if list.count < Self.limit {
                list.append(role)
            } else { return false }
            versions[role.id, default: 0] += 1
            return true
        case .roleException:
            guard manages, let room = post.room, let access = post.channelAccess,
                  let index = list.firstIndex(where: { $0.id == post.roleID }) else { return false }
            var role = list[index]
            role.channelExceptions[room] = access == role.channels ? nil : access
            guard role.isValid else { return false }
            list[index] = role
            versions[role.id, default: 0] += 1
            return true
        case .roleRemoved:
            // Someone may have been given it a moment ago on another phone. They'd turn into a Member, with
            // more than was ever meant, so the role stays until everyone has another.
            guard manages, let id = post.roleID, role(id) != nil, !Set(assigned.keys).union(adding.keys).contains(where: {
                isGiven(id, to: $0) && Self.level($0, in: levels) < GroupRole.manageLevel
            }) else { return false }
            list.removeAll { $0.id == id }
            versions[id] = nil
            deleted.insert(id)
            return true
        case .roleAssigned:
            // Only for people below the sender: never an admin's own role, another admin's or the owner's.
            guard manages, let target, Self.level(target, in: levels) < senderLevel, target != by else { return false }
            if let id = post.roleID {
                guard let role = role(id) else { return false }
                // The role was changed to let people invite or remove since this invitation was asked for. An invitation
                // never gives that, so they stay a Guest until an admin gives them a role themselves.
                if let started = adding[target], started.isInvitation, started.joinAs == .role(id), assigned[target] != id, role.people != .neither {
                    adding[target] = GroupRoleAdding(joinAs: .guest, isInvitation: true, before: started.before)
                    return true
                }
                // Their invitation went through, but their channels may still have to open.
                if adding[target]?.joinAs != .role(id) { adding[target] = nil }
                assigned[target] = id
            } else if assigned.removeValue(forKey: target) != nil {
                // What the role kept closed still has to open.
                adding[target] = GroupRoleAdding(joinAs: .member, isInvitation: false, before: nil)
            }
            lowering.remove(target)
            return true
        case .memberLowered:
            guard manages, let target, assigned[target] != nil,
                  (GroupRole.member.rawValue..<GroupRole.manageLevel).contains(Self.level(target, in: levels)) else { return false }
            lowering.insert(target)
            adding[target] = nil
            return true
        case .rolesSettled:
            guard manages, let settled = post.revision, settled <= revision else { return false }
            for room in post.settled ?? [] { confirmed[room] = max(confirmed[room] ?? 0, settled) }
        case .channelRequest:
            guard !list.isEmpty, manages || own?.addsChannels == true, let id = post.requestID, let name = post.name,
                  !requests.contains(where: { $0.id == id }), requests.count < 50 else { return false }
            requests.append(GroupChannelRequest(id: id, name: name, by: by, access: manages ? post.roleAccess ?? [:] : [:]))
        case .channelRequestDone:
            guard let id = post.requestID, senderLevel >= GroupRole.owner.rawValue
                || requests.contains(where: { $0.id == id && $0.by == by }) else { return false }
            finished(request: id)
        case .memberInvited:
            guard let target else { return false }
            // From an admin's phone, it means they have their role and their channels, or won't be invited.
            if manages {
                invited.removeAll { $0.username == target }
                adding[target] = nil
                return false
            }
            // Only a request. Naming someone who's already here changes nothing about them.
            guard let own, own.people != .neither, !invited.contains(where: { $0.username == target }),
                  invited.count < 100, invited.count(where: { $0.by == by }) < Self.requestsEach else { return false }
            invited.append(GroupRoleInvite(username: target, by: by, joinAs: own.joinAs))
        case .memberAdded:
            guard manages, let target, var joinAs = post.joinAs, adding[target] == nil,
                  invited.contains(where: { $0.username == target }), Self.level(target, in: levels) < senderLevel else { return false }
            // Never a role that can invite in turn, and never one from an earlier time in the group. It's theirs only
            // once the server has taken the invitation, which an admin's phone then says with `roleAssigned`.
            if case .role(let id) = joinAs, role(id)?.people != .neither { joinAs = .guest }
            adding[target] = GroupRoleAdding(joinAs: joinAs, isInvitation: true, before: post.before)
            assigned[target] = nil
            lowering.remove(target)
            return true
        case .memberRemoved:
            guard let target else { return false }
            // From an admin's phone, it means they're out of the docs too.
            if manages { removed[target] = nil; return false }
            guard own?.people == .inviteAndRemove, Self.level(target, in: levels) < senderLevel else { return false }
            removed[target] = by
            adding[target] = nil
            invited.removeAll { $0.username == target }
            return true
        default:
            return nil
        }
        return false
    }

    /// The group level someone gets with an invitation that was asked for. One with a role comes in as a Guest: the
    /// role's own level follows once `roleAssigned` says it's theirs, so it never counts as a Member without it.
    func level(joiningAs join: RoleJoin) -> Int { join == .member ? GroupRole.member.rawValue : GroupRole.guest.rawValue }

    /// After a gap, a snapshot from an admin or the owner stands in for what couldn't be read. One without roles says
    /// the group has none, unless its sender didn't know, or something about roles was read here.
    mutating func take(snapshot: GroupRoles?, isUnknown: Bool = false) {
        if snapshot == nil, !isUnknown, !everExisted, ask == nil, supports.isEmpty { isIncomplete = false }
        // The first post of a group's new rooms after a handover is one too, and nothing came before it.
        guard let snapshot, isIncomplete || (revision == 0 && !everExisted && snapshot.everExisted) else { return }
        let known = supports
        self = snapshot
        supports.formUnion(known)
        isIncomplete = false
    }

    var isValid: Bool {
        list.count <= Self.limit && list.allSatisfy(\.isValid) && Set(list.map(\.id)).count == list.count
            && requests.count <= 50 && requests.allSatisfy { GroupNames.channel($0.name) == $0.name }
    }
}
