import Foundation
import TotalityCore

/// Per-role and per-person access grants for a restricted group doc.
///
/// Stricter invariant: non-members never hold access, Members and Guests are capped at `50`,
/// and lowering or removing an Admin (`75`) is owner-only.
public struct GroupDocGrants: Codable, Equatable, Sendable {
    public var roleGrants: [GroupRole: GroupDocAccess]
    public var userGrants: [String: GroupDocAccess]
    /// Custom roles' levels, under their own key: `roleGrants` drops role numbers it doesn't know. A role
    /// that isn't here has no access.
    public var customRoles: [UUID: GroupDocAccess]

    public init(roleGrants: [GroupRole: GroupDocAccess] = [:], userGrants: [String: GroupDocAccess] = [:],
                customRoles: [UUID: GroupDocAccess] = [:]) {
        self.roleGrants = roleGrants
        self.customRoles = customRoles
        self.userGrants = Dictionary(
            userGrants.map { (GroupsModel.handle($0.key), $0.value) },
            uniquingKeysWith: { _, latest in latest }
        )
    }

    private enum CodingKeys: String, CodingKey {
        case roleGrants, userGrants, customRoles
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawRoles = try container.decodeIfPresent([String: GroupDocAccess].self, forKey: .roleGrants) ?? [:]
        var decodedRoles: [GroupRole: GroupDocAccess] = [:]
        for (key, value) in rawRoles {
            if let raw = Int(key), let role = GroupRole(rawValue: raw) {
                decodedRoles[role] = value
            }
        }
        let rawUsers = try container.decodeIfPresent([String: GroupDocAccess].self, forKey: .userGrants) ?? [:]
        self.roleGrants = decodedRoles
        let rawCustom = try container.decodeIfPresent([String: GroupDocAccess].self, forKey: .customRoles) ?? [:]
        self.customRoles = Dictionary(
            rawCustom.compactMap { key, value in UUID(uuidString: key).map { ($0, value) } },
            uniquingKeysWith: { _, latest in latest }
        )
        self.userGrants = Dictionary(
            rawUsers.map { (GroupsModel.handle($0.key), $0.value) },
            uniquingKeysWith: { _, latest in latest }
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        let rawRoles = Dictionary(uniqueKeysWithValues: roleGrants.map { (String($0.key.rawValue), $0.value) })
        try container.encode(rawRoles, forKey: .roleGrants)
        try container.encode(userGrants, forKey: .userGrants)
        if !customRoles.isEmpty {
            try container.encode(Dictionary(uniqueKeysWithValues: customRoles.map { ($0.key.uuidString, $0.value) }), forKey: .customRoles)
        }
    }

    public func access(for member: GroupMember) -> GroupDocAccess {
        if member.role == .owner { return .edit }
        if let explicit = userGrants[member.username.lowercased()] {
            return explicit
        }
        // Never a Member's level: the doc's list says nothing about this role until someone adds it.
        if let custom = member.customRole { return customRoles[custom.id] ?? .noAccess }
        if let byRole = roleGrants[member.role] {
            return byRole
        }
        return member.role == .admin ? .edit : .noAccess
    }

    public func expectedLevel(for member: GroupMember) -> Int? {
        if member.role == .owner { return GroupRole.owner.rawValue }
        let grant = access(for: member)
        guard let level = grant.powerLevel else { return nil }
        switch member.role {
        case .owner:
            return GroupRole.owner.rawValue
        case .admin:
            return grant == .edit ? GroupRole.admin.rawValue : level
        case .member, .guest:
            return min(level, GroupRole.member.rawValue)
        }
    }
}

struct GroupDocGrantsPost: Codable, Equatable, Sendable {
    var v = 1
    var kind = "docGrants"
    var grants: GroupDocGrants

    func encoded() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }

    static func decode(_ body: String) -> GroupDocGrantsPost? {
        guard body.utf8.count <= 32_768,
              let post = try? JSONDecoder().decode(GroupDocGrantsPost.self, from: Data(body.utf8)),
              post.v == 1, post.kind == "docGrants" else { return nil }
        return post
    }
}

/// Validated state of a group doc room combining group roster/grants replay with `GroupDocReplay`.
public struct GroupDocRoomState: Equatable, Sendable {
    public let room: String
    public let binding: Group.Binding
    public let grants: GroupDocGrants?
    /// The access is the doc's first, or the owner's. Later changes from an admin aren't the owner's phone's to act on.
    let grantsAreFirstOrOwners: Bool
    public let replay: GroupDocReplay

    public var isVoided: Bool { replay.isVoided }
    public var voidReason: String? { replay.voidReason }
    public var docID: UUID? { replay.docID }
    public var isComplete: Bool { replay.isComplete }
    public var isClosed: Bool { replay.isClosed }
    public var hasUnreadable: Bool { replay.hasUnreadable }
    public var hasUncoveredGap: Bool { replay.hasUncoveredGap }
    public var comments: [GroupDocComment] { replay.comments }
    public var sanitizedHistory: SharedRoomHistory { replay.sanitizedHistory }

    public static func reading(
        room: String,
        history: SharedRoomHistory,
        in group: Group,
        doc: GroupDoc,
        grants explicitGrants: GroupDocGrants? = nil
    ) -> GroupDocRoomState {
        let binding = Group.binding(history, to: group.room, owner: group.owner, target: .doc)
        let owner = group.owner?.lowercased()
        let currentMembers = Dictionary(
            group.members.map { ($0.username.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )

        // Extract latest valid encrypted grants post inside the doc room.
        var replayedGrants: GroupDocGrants?
        let standing = EarlierStanding(group: group, doc: doc)
        var judged: [SharedRoomEvent] = []
        var counted: [String: Int] = [:]
        var firstOrOwners = false, sawEarlier = false
        var levels: [String: Int] = [:]
        /// Says what someone counts for from here on, when that isn't what the room says.
        func judge(at date: Date) {
            let now = standing.judge(levels, at: date, grants: replayedGrants)
            guard now != counted else { return }
            judged.append(.roles(now))
            counted = now
        }
        for (index, event) in history.events.enumerated() {
            switch event {
            case .roles(let now):
                levels = index == 0 ? history.groupOpening(now) : now
                counted = levels
                judged.append(event)
            case .post(_, let sender, let date, let body):
                if index > 0, !standing.isEmpty { judge(at: date) }
                judged.append(event)
                let senderLevel = levels[sender] ?? levels.first(where: { $0.key.lowercased() == sender.lowercased() })?.value ?? 0
                guard senderLevel >= GroupRole.manageLevel, let post = GroupDocGrantsPost.decode(body) else { continue }
                let touchesAdmin = currentMembers.values.contains { member in
                    member.role == .admin && (post.grants.expectedLevel(for: member) ?? 0) < GroupRole.admin.rawValue
                }
                if touchesAdmin && senderLevel < GroupRole.owner.rawValue { continue }
                replayedGrants = post.grants
                firstOrOwners = !sawEarlier || senderLevel >= GroupRole.owner.rawValue
                sawEarlier = true
            case .unreadable:
                judged.append(event)
                replayedGrants = nil
                sawEarlier = true
            }
        }
        let effectiveGrants = explicitGrants ?? replayedGrants
        // Everyone else is held to exactly what the group says, as in a group without custom roles.
        var counting = history
        if !standing.isEmpty {
            func now(_ levels: [String: Int]) -> [String: Int] { standing.judge(levels, at: nil, grants: effectiveGrants) }
            let members = history.members.map { member in
                SharedRoomMember(username: member.username, level: now([member.username: member.level])[member.username] ?? member.level, isInvited: member.isInvited)
            }
            var settings = history.powerSettingsHistory
            if let last = settings.indices.last { settings[last].users = now(settings[last].users) }
            counting = history.judged(events: judged, members: members, powerSettingsHistory: settings)
        }

        func allowedHistorical(_ levels: [String: Int]) -> Bool {
            for (user, level) in levels {
                let handle = user.lowercased()
                if handle == owner { continue }
                if level > GroupRole.admin.rawValue { return false }
                if !group.maxHistoricalLevels.isEmpty {
                    guard let maxGroup = group.maxHistoricalLevels[handle] else { return false }
                    if level >= GroupRole.manageLevel && maxGroup < GroupRole.manageLevel { return false }
                }
            }
            return true
        }

        let activeMemberHandles = Set(counting.members.map { $0.username.lowercased() })

        func isAllowed(handle: String, level: Int) -> Bool {
            if handle == owner || (level < 0 && standing.knows(handle)) { return true }
            guard let member = currentMembers[handle] else { return false }
            if !doc.restricted {
                switch member.role {
                case .owner:
                    return true
                case .admin:
                    return level <= GroupRole.admin.rawValue
                case .member:
                    let access = member.customRole?.access(toDoc: doc.room) ?? group.docDefault
                    guard let cap = access.powerLevel else { return false }
                    return level <= cap
                case .guest:
                    return false
                }
            } else if let effectiveGrants {
                guard let cap = effectiveGrants.expectedLevel(for: member) else { return false }
                return level <= cap
            } else {
                // Restricted doc with no verified gap-free grants: void if any non-admin occupant exists
                // or any non-owner/admin holds > 0; never default to 50.
                return member.role == .admin && level <= GroupRole.admin.rawValue
            }
        }

        func allowedCurrent(_ levels: [String: Int]) -> Bool {
            for (user, level) in levels {
                let handle = user.lowercased()
                if !activeMemberHandles.isEmpty && !activeMemberHandles.contains(handle) { continue }
                guard isAllowed(handle: handle, level: level) else { return false }
            }
            for occupant in counting.members {
                let handle = occupant.username.lowercased()
                let explicit = levels.first(where: { $0.key.lowercased() == handle })?.value ?? 0
                guard isAllowed(handle: handle, level: max(occupant.level, explicit)) else { return false }
            }
            return true
        }

        let replay = GroupDocReplay.replay(
            counting,
            expectedDocID: doc.docID,
            owner: group.owner,
            validatePowerSettings: { settingsList in
                guard !settingsList.isEmpty else { return false }
                for (index, settings) in settingsList.enumerated() {
                    guard GroupDocReplay.isPinned(settings, owner: group.owner) else { return false }
                    guard allowedHistorical(settings.users) else { return false }
                    if index == settingsList.count - 1 {
                        guard allowedCurrent(settings.users) else { return false }
                    }
                }
                return true
            },
            validateRoles: { roles, isCurrent in
                allowedHistorical(roles) && (!isCurrent || allowedCurrent(roles))
            }
        )

        return GroupDocRoomState(room: room, binding: binding, grants: effectiveGrants, grantsAreFirstOrOwners: firstOrOwners, replay: replay)
    }
}

extension Group {
    /// Whether the owner's phone may give `member` more in `doc`: only on the strength of access the owner set or the doc
    /// started with. Admins may say what a custom role gets in docs that follow the group, but nothing beyond that.
    func ownerRaises(_ member: GroupMember, in doc: GroupDoc, grantsAreFirstOrOwners: Bool) -> Bool {
        guard !docsChangedByAdmin.contains(doc.room) else { return false }
        if doc.restricted { return grantsAreFirstOrOwners }
        return member.customRole != nil || ownerDocDefault == docDefault
    }
}

/// Doc levels change only on the owner's phone, so after an admin changes someone's role their doc rooms keep the
/// old level for a while. That isn't tampering, but it counts for nothing either: from the moment of the change
/// they're held to what they may do now. It covers only a level that same person really had in this doc. Any other
/// is left as it is, and voids the doc.
private struct EarlierStanding {
    let group: Group
    let doc: GroupDoc

    var isEmpty: Bool { group.roles.earlier.isEmpty }
    func knows(_ handle: String) -> Bool { group.roles.earlier[handle] != nil }

    /// Below anything the room asks for: out, though the room hasn't let them go.
    private static let out = -1

    private struct Unknown: Error {}

    private func cap(roleID: UUID?, inherited: GroupDocAccess, isOut: Bool, handle: String, grants: GroupDocGrants?, isPast: Bool) throws -> Int {
        if isOut { return Self.out }
        let group = inherited.powerLevel ?? Self.out
        guard doc.restricted || (isPast && grants != nil) else { return group }
        // The doc's own list decides, and without it nothing can be said.
        guard let grants else { throw Unknown() }
        let person = GroupMember(username: handle, role: .member, customRole: roleID.map { GroupCustomRole(id: $0, name: "") })
        let own = grants.expectedLevel(for: person) ?? Self.out
        // A doc that follows the group now may have had its own list then.
        return doc.restricted ? own : max(own, group)
    }

    private func cap(_ past: GroupEarlierDocs, _ handle: String, _ grants: GroupDocGrants?) throws -> Int {
        try cap(roleID: past.roleID, inherited: past.exceptions[doc.room] ?? past.docs, isOut: past.isOut, handle: handle, grants: grants, isPast: true)
    }

    private func cap(_ member: GroupMember?, _ handle: String, _ grants: GroupDocGrants?, isPast: Bool) throws -> Int {
        guard let member else { return Self.out }
        return try cap(roleID: member.customRole?.id, inherited: member.customRole?.access(toDoc: doc.room) ?? group.docDefault,
                       isOut: group.roles.isLeaving(handle), handle: handle, grants: grants, isPast: isPast)
    }

    /// `date` is nil for now.
    func judge(_ levels: [String: Int], at date: Date?, grants: GroupDocGrants?) -> [String: Int] {
        guard !isEmpty else { return levels }
        var judged = levels
        for (user, level) in levels where level <= GroupRole.member.rawValue {
            let handle = user.lowercased()
            // Whatever they were before or are now, nothing counts from while they were being taken out.
            if let date, group.roles.earlier[handle]?.contains(where: { $0.isOut && $0.from.map { date >= $0 } == true && date < $0.until }) == true {
                judged[user] = min(level, Self.out)
                continue
            }
            guard let past = group.roles.earlier[handle], let first = past.first, date.map({ $0 >= first.until }) ?? true else { continue }
            let member = group.members.first { $0.username.lowercased() == handle }
            let current: Int
            if member?.role == .member || group.roles.removed[handle] != nil {
                guard let now = try? cap(member, handle, grants, isPast: date != nil) else { continue }
                current = now
            } else {
                // An Admin's, a Guest's or a stranger's access now has nothing to do with custom roles.
                guard date != nil else { continue }
                current = level
            }
            guard let had = try? past.map({ try cap($0, handle, grants) }).max(), level <= max(had, current) else { continue }
            var allowed = current
            if let date, let then = past.first(where: { $0.until > date }) {
                guard let was = try? cap(then, handle, grants) else { continue }
                allowed = was
            }
            judged[user] = min(level, allowed)
        }
        return judged
    }
}
