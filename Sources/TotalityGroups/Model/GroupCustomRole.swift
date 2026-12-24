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

    /// Levels sit between Member and Admin only where the server needs them to: a room's invite and kick
    /// levels. An app from before custom roles reads both as Member.
    static let inviteLevel = 55
    static let removeLevel = 60
    static let readLevel = 0
    /// What posting in a channel needs once a group has custom roles. Guests are at it; readers are below it.
    /// Well under the 50 at which Messages and the server's guard take a room for a broadcast channel.
    static let postLevel = GroupRole.guest.rawValue

    var groupLevel: Int {
        switch people {
        case .neither: GroupRole.member.rawValue
        case .invite: Self.inviteLevel
        case .inviteAndRemove: Self.removeLevel
        }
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
        let channelRooms = Set(group.channels.map(\.room)), docRooms = Set(group.docs.map(\.room))
        var role = self
        role.channelExceptions = channelExceptions.filter { channelRooms.contains($0.key) && $0.value != channels }
        role.docExceptions = docExceptions.filter { docRooms.contains($0.key) && $0.value != docs }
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

/// Someone invited by a person with a custom role, who gets their role from an admin's or the owner's phone.
public struct GroupRoleInvite: Codable, Hashable, Sendable {
    public let username: String
    public let by: String
    public let joinAs: RoleJoin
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
    public private(set) var requests: [GroupChannelRequest] = []
    public private(set) var invited: [GroupRoleInvite] = []
    /// People someone with a custom role removed, by handle, whose docs an admin's phone still has to clear.
    public private(set) var removed: [String: String] = [:]
    /// Something about the roles couldn't be read on this device, so nothing is changed on their say-so.
    public private(set) var isIncomplete = false
    /// The most any role, or Members, ever had in the group's docs. Nil in a group that never had custom
    /// roles. Doc levels change only on the owner's phone, so an older, higher level can outlast the change.
    public private(set) var docCeiling: GroupDocAccess?
    private var highestDocDefault = GroupDocAccess.noAccess
    /// Someone has posted everything about roles in one piece, for phones that can't read what came before.
    private(set) var hasSnapshot = false

    static let feature = "roles"
    static let limit = 20

    enum CodingKeys: String, CodingKey {
        case list, assigned, supports, requests, invited, removed, docCeiling
    }

    public init() {}

    public func role(_ id: UUID?) -> GroupCustomRole? { id.flatMap { id in list.first { $0.id == id } } }

    /// The role in force for someone at `level` in the group room.
    public func role(of username: String, level: Int) -> GroupCustomRole? {
        guard (GroupRole.member.rawValue..<GroupRole.manageLevel).contains(level) else { return nil }
        return role(assigned[username.lowercased()])
    }

    public var everExisted: Bool { docCeiling != nil }

    // MARK: Replay

    private static func level(_ username: String, in levels: [String: Int]) -> Int {
        let handle = username.lowercased()
        return levels[handle] ?? levels.first { $0.key.lowercased() == handle }?.value ?? 0
    }

    mutating func sawDocDefault(_ access: GroupDocAccess) {
        highestDocDefault = max(highestDocDefault, access)
        if let docCeiling { self.docCeiling = max(docCeiling, access) }
    }

    mutating func sawGap() { isIncomplete = true }

    /// Becoming an Admin or a Guest ends a custom role.
    mutating func levelsChanged(from old: [String: Int], to new: [String: Int]) {
        for handle in assigned.keys {
            let before = Self.level(handle, in: old), after = Self.level(handle, in: new)
            if (after >= GroupRole.manageLevel && before < GroupRole.manageLevel)
                || (after < GroupRole.member.rawValue && before >= GroupRole.member.rawValue) { assigned[handle] = nil }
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
    mutating func take(_ post: GroupPost, from sender: String, levels: [String: Int]) -> Bool {
        let senderLevel = Self.level(sender, in: levels)
        let manages = senderLevel >= GroupRole.manageLevel
        let own = role(of: sender, level: senderLevel)
        let by = sender.lowercased()
        let target = post.username.map(GroupsModel.handle)
        switch post.kind {
        case .supports:
            if post.features?.contains(Self.feature) == true { supports.insert(by) }
        case .role:
            guard manages, let role = post.role else { break }
            if let index = list.firstIndex(where: { $0.id == role.id }) {
                list[index] = role
            } else if list.count < Self.limit {
                list.append(role)
            } else { break }
            docCeiling = ([docCeiling ?? highestDocDefault, role.docs] + role.docExceptions.values).max()
        case .roleRemoved:
            // Someone may have been given it a moment ago on another phone. They'd turn into a Member, with
            // more than was ever meant, so the role stays until everyone has another.
            guard manages, let id = post.roleID, !assigned.contains(where: {
                $0.value == id && Self.level($0.key, in: levels) < GroupRole.manageLevel
            }) else { break }
            list.removeAll { $0.id == id }
        case .roleAssigned:
            // Only for people below the sender: never an admin's own role, another admin's or the owner's.
            guard manages, let target, Self.level(target, in: levels) < senderLevel, target != by else { break }
            if let id = post.roleID {
                if role(id) != nil { assigned[target] = id }
            } else { assigned[target] = nil }
        case .channelRequest:
            guard manages || own?.addsChannels == true, let id = post.requestID, let name = post.name,
                  !requests.contains(where: { $0.id == id }), requests.count < 50 else { break }
            requests.append(GroupChannelRequest(id: id, name: name, by: by, access: manages ? post.roleAccess ?? [:] : [:]))
        case .channelRequestDone:
            guard let id = post.requestID, senderLevel >= GroupRole.owner.rawValue
                || requests.contains(where: { $0.id == id && $0.by == by }) else { break }
            finished(request: id)
        case .memberInvited:
            guard let target else { break }
            // From an admin's phone, it means they have their role and their channels.
            if manages { invited.removeAll { $0.username == target }; break }
            guard let own, own.people != .neither, Self.level(target, in: levels) < GroupRole.manageLevel else { break }
            invited.removeAll { $0.username == target }
            if invited.count >= 100 { invited.removeFirst() }
            invited.append(GroupRoleInvite(username: target, by: by, joinAs: own.joinAs))
            // A role from an earlier time in the group doesn't come back with them.
            if Self.level(target, in: levels) < GroupRole.member.rawValue { assigned[target] = nil }
            removed[target] = nil
        case .memberRemoved:
            guard let target else { break }
            // From an admin's phone, it means they're out of the docs too.
            if manages { removed[target] = nil; break }
            guard own?.people == .inviteAndRemove, Self.level(target, in: levels) < senderLevel else { break }
            removed[target] = by
            invited.removeAll { $0.username == target }
        default:
            return false
        }
        return true
    }

    /// After a gap, a snapshot from an admin or the owner stands in for what couldn't be read.
    mutating func take(snapshot: GroupRoles?) {
        guard let snapshot else { return }
        hasSnapshot = true
        guard isIncomplete else { return }
        let highest = highestDocDefault, known = supports
        self = snapshot
        hasSnapshot = true
        highestDocDefault = highest
        supports.formUnion(known)
        isIncomplete = false
        // What came before the gap isn't known, so neither is how high doc access once was.
        if docCeiling != nil { docCeiling = .edit }
    }

    var isValid: Bool {
        list.count <= Self.limit && list.allSatisfy(\.isValid) && Set(list.map(\.id)).count == list.count
            && requests.count <= 50 && requests.allSatisfy { GroupNames.channel($0.name) == $0.name }
    }
}
