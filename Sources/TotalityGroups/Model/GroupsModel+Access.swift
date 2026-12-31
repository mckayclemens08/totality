import Foundation
import TotalityCore

/// What the Access screen shows for one doc: who is in the group, what each role gets, and personal overrides.
///
/// An inherited doc follows the group: Admins can edit, Members get the group default and Guests get nothing.
/// Changing a role or adding a person turns it into a restricted doc that keeps every other level as it was.
public struct GroupDocAccessSnapshot: Equatable, Sendable {
    public let doc: GroupDoc
    public let restricted: Bool
    /// Everyone in the group except the owner, who always has full access and can't be listed or changed.
    public let roster: [GroupMember]
    /// The grants in force: stored ones for a restricted doc, the group's defaults for an inherited one.
    public let grants: GroupDocGrants
    public let docDefault: GroupDocAccess
    /// Only the owner may lower or remove an Admin.
    public let callerIsOwner: Bool
    /// The group's custom roles.
    public var customRoles: [GroupCustomRole] = []

    public static let roles: [GroupRole] = [.admin, .member, .guest]

    /// The level a role gets in an inherited doc.
    public static func inherited(_ role: GroupRole, docDefault: GroupDocAccess) -> GroupDocAccess {
        switch role {
        case .owner, .admin: .edit
        case .member: docDefault
        case .guest: .noAccess
        }
    }

    public static func inheritedGrants(docDefault: GroupDocAccess) -> GroupDocGrants {
        GroupDocGrants(roleGrants: Dictionary(uniqueKeysWithValues: roles.map { ($0, inherited($0, docDefault: docDefault)) }))
    }

    public func access(for role: GroupRole) -> GroupDocAccess {
        grants.roleGrants[role] ?? fallback(for: role)
    }

    /// What a role gets with no stored grant. Restricted docs use the same fallback the room levels are set from.
    private func fallback(for role: GroupRole) -> GroupDocAccess {
        guard restricted else { return Self.inherited(role, docDefault: docDefault) }
        return role >= .admin ? .edit : .noAccess
    }

    public func access(for role: GroupCustomRole) -> GroupDocAccess {
        restricted ? grants.customRoles[role.id] ?? .noAccess : role.access(toDoc: doc.room)
    }

    /// Whether a role still has the level it would get from the group.
    public func isGroupDefault(_ role: GroupRole) -> Bool {
        access(for: role) == Self.inherited(role, docDefault: docDefault)
    }

    /// The level someone gets from their role alone, ignoring any personal override.
    public func roleAccess(for member: GroupMember) -> GroupDocAccess {
        member.customRole.map { access(for: $0) } ?? access(for: member.role)
    }

    public func override(for member: GroupMember) -> GroupDocAccess? {
        grants.userGrants[member.username.lowercased()]
    }

    /// People with a personal level, in roster order.
    public var overrides: [GroupMember] { roster.filter { override(for: $0) != nil } }

    /// People who can still be given a personal level.
    public var addable: [GroupMember] { roster.filter { override(for: $0) == nil && canChange($0.role) } }

    /// Whether the caller may change this role's level, or a person who has it.
    public func canChange(_ role: GroupRole) -> Bool {
        role != .owner && (role != .admin || callerIsOwner)
    }

    /// The levels a role or person may be given, highest first.
    public static let levels: [GroupDocAccess] = [.edit, .comment, .view, .noAccess]

    public func setting(_ access: GroupDocAccess, for role: GroupRole) -> GroupDocGrants {
        var next = fullGrants
        next.roleGrants[role] = access
        return next
    }

    /// Only for a doc with its own list. In one that follows the group, the role itself says so.
    public func setting(_ access: GroupDocAccess, for role: GroupCustomRole) -> GroupDocGrants {
        var next = fullGrants
        next.customRoles[role.id] = access
        return next
    }

    public func setting(_ access: GroupDocAccess, for member: GroupMember) -> GroupDocGrants {
        var next = fullGrants
        next.userGrants[member.username.lowercased()] = access
        return next
    }

    public func removingOverride(for member: GroupMember) -> GroupDocGrants {
        var next = fullGrants
        next.userGrants[member.username.lowercased()] = nil
        return next
    }

    /// The grants with every role written out, so restricting an inherited doc keeps the other roles' levels.
    private var fullGrants: GroupDocGrants {
        var next = grants
        for role in Self.roles where next.roleGrants[role] == nil {
            next.roleGrants[role] = fallback(for: role)
        }
        for role in customRoles { next.customRoles[role.id] = access(for: role) }
        return next
    }
}

extension GroupDocAccess {
    public var label: String {
        switch self {
        case .edit: "Can edit"
        case .comment: "Can comment"
        case .view: "View only"
        case .noAccess: "No access"
        }
    }
}

extension GroupsModel {
    /// Whether the caller may open a doc's Access screen: whoever made it, if they still manage the group. The
    /// server lets nobody else change a doc's levels, so an admin's change to another's doc could only fail.
    public func canManageAccess(of doc: GroupDoc, in group: Group, accessLevel: Int) -> Bool {
        guard !doc.pool, let role = ownRole(in: group) else { return false }
        return role.manages && accessLevel >= GroupRole.owner.rawValue
    }

    #if DEBUG
    static func sampleDocAccess(_ doc: GroupDoc, in group: Group) -> GroupDocAccessSnapshot {
        GroupDocAccessSnapshot(
            doc: doc, restricted: false, roster: group.members.filter { $0.role != .owner },
            grants: GroupDocGrants(roleGrants: [.admin: .edit, .member: .edit, .guest: .view], userGrants: ["sam": .comment]),
            docDefault: .edit, callerIsOwner: true
        )
    }
    #endif

    /// Reads a doc's access from fresh server state. Fails closed offline.
    public func docAccessSnapshot(_ doc: GroupDoc, in shown: Group) async throws -> GroupDocAccessSnapshot {
        #if DEBUG
        if debugDocs { return Self.sampleDocAccess(doc, in: shown) }
        #endif
        guard !closed else { throw SharedRoomError.notAllowed }
        let groupHistory = try await rooms.historyForAccessCheck(of: shown.room)
        guard let group = readGroup(groupHistory, room: shown.room), !group.listingIncomplete,
              let own = await rooms.ownUsername,
              let ownRole = group.role(of: own), ownRole.manages,
              let liveDoc = group.docs.first(where: { $0.room == doc.room }), !liveDoc.pool,
              rooms.membership(in: liveDoc.room) == .joined,
              try await rooms.publicationHistory(of: shown.room).isEncrypted else {
            throw SharedRoomError.notAllowed
        }
        let state = try await readDoc(liveDoc, in: group)
        guard let docRole = state.sanitizedHistory.members.first(where: { $0.username.lowercased() == own.lowercased() && !$0.isInvited }),
              docRole.level >= GroupRole.manageLevel else {
            throw SharedRoomError.notAllowed
        }
        let roster = try await rooms.freshMembers(of: group.room)
            .compactMap { member -> GroupMember? in
                guard let role = GroupRole(level: member.level), role != .owner else { return nil }
                return GroupMember(username: member.username, role: role, isInvited: member.isInvited,
                                   customRole: group.roles.role(of: member.username, level: member.level))
            }
            .sorted { $0.role != $1.role ? $0.role > $1.role : $0.username.lowercased() < $1.username.lowercased() }
        let grants: GroupDocGrants
        if liveDoc.restricted {
            // Without readable grants the screen can't say who has access, so it refuses rather than guessing.
            guard let stored = state.grants else { throw SharedRoomError.failed("This doc’s access couldn’t be read.") }
            grants = stored
        } else {
            grants = GroupDocAccessSnapshot.inheritedGrants(docDefault: group.docDefault)
        }
        return GroupDocAccessSnapshot(
            doc: liveDoc,
            restricted: liveDoc.restricted,
            roster: roster,
            grants: grants,
            docDefault: group.docDefault,
            callerIsOwner: ownRole == .owner,
            customRoles: group.roles.list
        )
    }

    /// Saves new grants. An inherited doc becomes restricted first; a restricted one is updated in place.
    @discardableResult
    public func saveDocAccess(_ grants: GroupDocGrants, for snapshot: GroupDocAccessSnapshot, in group: Group) async -> Bool {
        guard !isWorking, !closed else { return false }
        guard await closeEditorViews(of: snapshot.doc, exceptEditorsUnder: grants, callerIsOwner: snapshot.callerIsOwner, in: group) else {
            accessReport = nil
            notice = Self.editorViewsStillOpen
            return await syncEditorViews(after: false, of: snapshot.doc, in: group)
        }
        let saved = snapshot.restricted
            ? await setDocAccess(snapshot.doc, grants: grants, in: group)
            : await restrict(snapshot.doc, grants: grants, in: group)
        return await syncEditorViews(after: saved, of: snapshot.doc, in: group)
    }

    /// Puts a restricted doc back on the group's defaults, then posts a fresh copy for anyone newly added.
    @discardableResult
    public func restoreGroupAccess(_ doc: GroupDoc, in group: Group) async -> Bool {
        guard !isWorking, !closed else { return false }
        let inherited = GroupDocAccessSnapshot.inheritedGrants(docDefault: (self.group(group.room) ?? group).docDefault)
        guard await closeEditorViews(of: doc, exceptEditorsUnder: inherited, in: group) else {
            notice = Self.editorViewsStillOpen
            return await syncEditorViews(after: false, of: doc, in: group)
        }
        let restored = await syncEditorViews(after: await restoreInheritance(doc, in: group), of: doc, in: group)
        if restored { await loadDocs(in: group) }
        return restored
    }
}

/// One save of a doc's access, person by person (approved mockup X80), so a change that didn't go through for
/// someone can be seen and tried again.
public struct GroupDocAccessReport: Equatable, Sendable {
    public struct Change: Equatable, Identifiable, Sendable {
        public let username: String
        /// The level asked for. No access means the person was to be removed.
        public let access: GroupDocAccess
        public let saved: Bool
        public var id: String { username }
    }

    public let room: String
    /// What was asked for, for another try.
    public let grants: GroupDocGrants
    public let changes: [Change]

    public var failed: [Change] { changes.filter { !$0.saved } }

    public var summary: String {
        let count = "\(changes.count) \(changes.count == 1 ? "change" : "changes")"
        return failed.isEmpty ? (changes.count == 1 ? "1 change saved" : "All \(count) saved") : "\(changes.count - failed.count) of \(count) saved"
    }

    /// After another try, which only touches the people still wrong, everyone from the first save is still listed.
    func merged(over earlier: Self) -> Self {
        let retried = Dictionary(changes.map { ($0.username, $0) }, uniquingKeysWith: { _, last in last })
        let kept = earlier.changes.map { change in
            retried[change.username] ?? Change(username: change.username, access: change.access, saved: true)
        }
        let known = Set(kept.map(\.username))
        return Self(room: room, grants: grants, changes: kept + changes.filter { !known.contains($0.username) })
    }
}

extension GroupsModel {
    /// Tries the same access again; only people whose level is still wrong are touched.
    @discardableResult
    public func retryAccess(_ report: GroupDocAccessReport, for snapshot: GroupDocAccessSnapshot, in group: Group) async -> Bool {
        let saved = await saveDocAccess(report.grants, for: snapshot, in: group)
        // Without a new report the retry stopped before it reached anyone, so the old one still stands.
        accessReport = accessReport.map { $0.merged(over: report) } ?? report
        return saved
    }
}
