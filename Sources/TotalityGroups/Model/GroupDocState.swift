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
        // The most this doc's own lists ever gave anyone, for changes the owner's phone hasn't finished.
        var highestGrant: GroupDocAccess?
        var levels: [String: Int] = [:]
        for (index, event) in history.events.enumerated() {
            switch event {
            case .roles(let now):
                levels = index == 0 ? history.groupOpening(now) : now
            case .post(_, let sender, _, let body):
                let senderLevel = levels[sender] ?? levels.first(where: { $0.key.lowercased() == sender.lowercased() })?.value ?? 0
                guard senderLevel >= GroupRole.manageLevel, let post = GroupDocGrantsPost.decode(body) else { continue }
                let touchesAdmin = currentMembers.values.contains { member in
                    member.role == .admin && (post.grants.expectedLevel(for: member) ?? 0) < GroupRole.admin.rawValue
                }
                if touchesAdmin && senderLevel < GroupRole.owner.rawValue { continue }
                replayedGrants = post.grants
                let given = Array(post.grants.roleGrants.values) + Array(post.grants.userGrants.values) + Array(post.grants.customRoles.values)
                highestGrant = ([highestGrant].compactMap { $0 } + given).max()
            case .unreadable:
                replayedGrants = nil
            }
        }
        let effectiveGrants = explicitGrants ?? replayedGrants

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

        let activeMemberHandles = Set(history.members.map { $0.username.lowercased() })

        // Doc levels change only on the owner's phone. Once a group has custom roles, someone may hold an older,
        // higher level until that phone is online, which isn't tampering: they never hold more than the group
        // once gave (`docCeiling`), and never an admin's level.
        func isUnfinished(_ handle: String, level: Int) -> Bool {
            guard let ceiling = doc.restricted ? highestGrant ?? group.roles.docCeiling : group.roles.docCeiling,
                  let cap = ceiling.powerLevel, group.roles.everExisted, level <= min(cap, GroupRole.member.rawValue) else { return false }
            guard let member = currentMembers[handle] else { return group.roles.removed[handle] != nil }
            return member.role == .member
        }

        func isAllowed(handle: String, level: Int) -> Bool {
            if handle == owner || isUnfinished(handle, level: level) { return true }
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
            for occupant in history.members {
                let handle = occupant.username.lowercased()
                let explicit = levels.first(where: { $0.key.lowercased() == handle })?.value ?? 0
                guard isAllowed(handle: handle, level: max(occupant.level, explicit)) else { return false }
            }
            return true
        }

        let replay = GroupDocReplay.replay(
            history,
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

        return GroupDocRoomState(room: room, binding: binding, grants: effectiveGrants, replay: replay)
    }
}
