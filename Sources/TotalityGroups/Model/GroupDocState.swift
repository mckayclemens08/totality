import Foundation
import TotalityCore

/// Per-role and per-person access grants for a restricted group doc.
///
/// Stricter invariant: non-members never hold access, Members and Guests are capped at `50`,
/// and lowering or removing an Admin (`75`) is owner-only.
public struct GroupDocGrants: Codable, Equatable, Sendable {
    public var roleGrants: [GroupRole: GroupDocAccess]
    public var userGrants: [String: GroupDocAccess]

    public init(roleGrants: [GroupRole: GroupDocAccess] = [:], userGrants: [String: GroupDocAccess] = [:]) {
        self.roleGrants = roleGrants
        self.userGrants = Dictionary(
            userGrants.map { (GroupsModel.handle($0.key), $0.value) },
            uniquingKeysWith: { _, latest in latest }
        )
    }

    private enum CodingKeys: String, CodingKey {
        case roleGrants, userGrants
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
    }

    public func access(for member: GroupMember) -> GroupDocAccess {
        if member.role == .owner { return .edit }
        if let explicit = userGrants[member.username.lowercased()] {
            return explicit
        }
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
        var firstOrOwners = false, sawEarlier = false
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
                firstOrOwners = !sawEarlier || senderLevel >= GroupRole.owner.rawValue
                sawEarlier = true
            case .unreadable:
                replayedGrants = nil
                sawEarlier = true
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

        func isAllowed(handle: String, level: Int) -> Bool {
            if handle == owner { return true }
            guard let member = currentMembers[handle] else { return false }
            if !doc.restricted {
                switch member.role {
                case .owner:
                    return true
                case .admin:
                    return level <= GroupRole.admin.rawValue
                case .member:
                    guard let cap = group.docDefault.powerLevel else { return false }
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

        return GroupDocRoomState(room: room, binding: binding, grants: effectiveGrants, grantsAreFirstOrOwners: firstOrOwners, replay: replay)
    }
}
