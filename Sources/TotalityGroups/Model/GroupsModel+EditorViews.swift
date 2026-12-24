import Foundation
import TotalityCore

extension GroupsModel {
    /// The docs people see. A database's editors' views have a room of their own that is never listed.
    public func listedDocs(of group: Group) -> [GroupDoc] {
        docs(of: group).filter { $0.docKind?.isCompanion != true }
    }

    /// The room the group lists for a database's editors' views, whether or not this phone is in it.
    func editorViewsRoom(for database: GroupDoc, in group: Group) -> GroupDoc? {
        guard database.docKind == .database, let id = database.docID else { return nil }
        let companion = GroupDocKind.editorViewsID(for: id)
        return group.docs.first { $0.docKind == .databaseViews && $0.docID == companion }
    }

    /// Who gets the editors' views: everyone in the group who can edit the database, and nobody else.
    static func editorViewsGrants(for access: GroupDocAccessSnapshot) -> GroupDocGrants {
        let editorsOnly = { (level: GroupDocAccess) -> GroupDocAccess in level == .edit ? .edit : .noAccess }
        // A level kept for someone who has left the group would be refused.
        let people = Set(access.roster.map { $0.username.lowercased() })
        return GroupDocGrants(
            roleGrants: Dictionary(uniqueKeysWithValues: GroupDocAccessSnapshot.roles.map { ($0, editorsOnly(access.access(for: $0))) }),
            userGrants: access.grants.userGrants.filter { people.contains($0.key.lowercased()) }.mapValues(editorsOnly)
        )
    }

    private static func canEdit(_ member: GroupMember, under grants: GroupDocGrants) -> Bool {
        (grants.expectedLevel(for: member) ?? 0) >= GroupRole.member.rawValue
    }

    static let editorViewsLate = SharedRoomError.failed("The editors’ views haven’t reached this phone yet.")
    static let editorViewsStillOpen = "Access didn’t change. Someone couldn’t be taken out of the editors’ views yet. Try again."

    // MARK: - For the database's screen

    /// What a database's screen uses to read and change its editors' views. Nil for anyone who can't edit it.
    public func editorViewsStore(for database: GroupDoc, accessLevel: Int, in shown: Group) -> EditorViewsStore? {
        guard database.docKind == .database, database.docID != nil, accessLevel >= GroupRole.member.rawValue else { return nil }
        let live = group(shown.room) ?? shown
        let manages = canManageAccess(of: database, in: live, accessLevel: accessLevel)
        // Below zero until this phone is in the room, so the screen reads again when it is.
        let changes = joinedEditorViews(for: database, in: live).map { docChanges[$0.room] ?? 0 } ?? -1
        return EditorViewsStore(
            canMake: manages, changes: changes,
            load: { [weak self] in
                guard let self else { throw SharedRoomError.notAllowed }
                return try await loadEditorViews(of: database, manages: manages, in: shown)
            },
            make: { [weak self] posts in
                guard let self else { throw SharedRoomError.notAllowed }
                try await makeEditorViews(for: database, posts: posts, in: shown)
            },
            post: { [weak self] body in
                guard let self else { throw SharedRoomError.notAllowed }
                let live = group(shown.room) ?? shown
                guard let room = joinedEditorViews(for: database, in: live) else { throw Self.editorViewsLate }
                try await checkEditorViewsAudience(room, of: database, in: live)
                try await postDocMutation(body, in: room, group: live)
            }
        )
    }

    private func joinedEditorViews(for database: GroupDoc, in group: Group) -> GroupDoc? {
        guard let listed = editorViewsRoom(for: database, in: group) else { return nil }
        return docs(of: group).first { $0.room == listed.room }
    }

    private func loadEditorViews(of database: GroupDoc, manages: Bool, in shown: Group) async throws -> GroupDocReplay? {
        let live = group(shown.room) ?? shown
        guard editorViewsRoom(for: database, in: live) != nil else { return nil }
        // Listed, but this phone isn't in it yet: being let in takes an admin's phone, so it isn't "none yet".
        guard let room = joinedEditorViews(for: database, in: live) else { throw Self.editorViewsLate }
        // An admin's phone puts right anything that changed while no admin's phone was around, before it reads.
        if manages { await syncEditorViews(of: database, in: live) }
        try await checkEditorViewsAudience(room, of: database, in: live)
        var state = try await readDoc(room, in: live)
        // Claimed by a phone that stopped before writing anything: made again from the start.
        if manages, !state.isComplete, !state.isClosed, !state.hasUncoveredGap { return nil }
        state = await settleDocCopy(room, state: state, own: await resolvedOwnUsername(), in: live)
        guard !state.isClosed, state.isComplete else { throw Self.editorViewsLate }
        return state.replay
    }

    private func makeEditorViews(for database: GroupDoc, posts: [String], in shown: Group) async throws {
        guard let id = database.docID else { throw SharedRoomError.notAllowed }
        let live = group(shown.room) ?? shown
        if editorViewsRoom(for: database, in: live) != nil {
            // Left half made: let the right people in, then write it.
            guard let room = joinedEditorViews(for: database, in: live), await syncEditorViews(of: database, in: live) else {
                throw Self.editorViewsLate
            }
            try await checkEditorViewsAudience(room, of: database, in: live)
            for body in posts { try await postDocMutation(body, in: room, group: live) }
            pendingIncompleteDocs[room.room] = nil
            return
        }
        let access = try await docAccessSnapshot(database, in: live)
        let grants = Self.editorViewsGrants(for: access)
        guard access.callerIsOwner || !Self.limitsAnAdmin(grants, access.roster) else {
            throw SharedRoomError.failed("Editors’ views are ready once the group’s owner opens this database.")
        }
        // Making the room is this screen's business, so a problem shows there and not as a group notice.
        let before = notice
        notice = nil
        let made = await createDocImpl(
            kind: .databaseViews, docID: GroupDocKind.editorViewsID(for: id), restricted: true,
            grants: grants, initialPayloads: { _ in posts }, in: live
        )
        let problem = notice
        notice = before
        guard made != nil else { throw SharedRoomError.failed(problem ?? "Editors’ views aren’t ready right now. Try again.") }
        scheduleOwnedDocPoolTopUps()
    }

    // MARK: - Keeping the room to editors

    /// The database's own room decides who its editors are. If anyone else is in the views' room, nothing is read
    /// from it or sent to it until an admin's phone has taken them out.
    func checkEditorViewsAudience(_ room: GroupDoc, of database: GroupDoc, in group: Group) async throws {
        let editors = Set(try await readDoc(database, in: group).sanitizedHistory.members
            .filter { $0.level >= GroupRole.member.rawValue }.map { $0.username.lowercased() })
        let inside = try await rooms.channelOccupants(room.room).map { $0.lowercased() }
        guard editors.isSuperset(of: inside) else {
            throw SharedRoomError.failed("Someone who can’t edit this database is still in the editors’ views. An admin opening it takes them out.")
        }
    }

    /// Sends a copy to an editor waiting for one, or asks for one, when the group's docs load.
    func settleEditorViews(_ room: GroupDoc, own: String?, in group: Group) async {
        guard let database = docs(of: group).first(where: { editorViewsRoom(for: $0, in: group)?.room == room.room }),
              (try? await checkEditorViewsAudience(room, of: database, in: group)) != nil,
              let state = try? await readDoc(room, in: group) else { return }
        _ = await settleDocCopy(room, state: state, own: own, in: group)
    }

    private static func limitsAnAdmin(_ grants: GroupDocGrants, _ roster: [GroupMember]) -> Bool {
        roster.contains { $0.role == .admin && !canEdit($0, under: grants) }
    }

    /// Before someone loses editing, takes them out of the editors' views and locks what's posted next with a new
    /// key. It goes first, so a change that stops halfway never leaves them inside. False if they may still be in.
    func closeEditorViews(of database: GroupDoc, to isLeaving: (GroupMember) -> Bool, in shown: Group) async -> Bool {
        let live = group(shown.room) ?? shown
        guard let room = editorViewsRoom(for: database, in: live), rooms.membership(in: room.room) == .joined,
              !mismatched.contains(Self.docPair(live.room, room)) else { return true }
        guard joinedEditorViews(for: database, in: live) != nil,
              let roster = try? await rooms.freshMembers(of: live.room),
              let inside = try? await rooms.freshMembers(of: room.room) else { return false }
        for person in inside {
            let handle = person.username.lowercased()
            guard let member = roster.first(where: { $0.username.lowercased() == handle }) else { continue }
            let role = GroupRole(level: member.level) ?? .guest
            guard role != .owner, isLeaving(GroupMember(username: member.username, role: role)) else { continue }
            guard await removeAndRotate(handle, from: room.room) else { return false }
        }
        return true
    }

    /// The same before a database's access changes.
    func closeEditorViews(of database: GroupDoc, exceptEditorsUnder grants: GroupDocGrants, callerIsOwner: Bool = true, in group: Group) async -> Bool {
        // Only the owner can lower another admin, and the change itself says so.
        await closeEditorViews(of: database, to: { ($0.role != .admin || callerIsOwner) && !Self.canEdit($0, under: grants) }, in: group)
    }

    /// The same before someone's role changes, in every database. Names what couldn't be done.
    func closeEditorViews(to handle: String, becoming role: GroupRole, in group: Group) async -> [String] {
        var missed: [String] = []
        let person = GroupMember(username: handle, role: role)
        for database in docs(of: group) where editorViewsRoom(for: database, in: group) != nil {
            do {
                let grants = try await docAccessSnapshot(database, in: group).grants
                guard !Self.canEdit(person, under: grants) else { continue }
                if !(await closeEditorViews(of: database, to: { $0.username.lowercased() == handle }, in: group)) {
                    missed.append("editors’ views")
                }
            } catch SharedRoomError.notAllowed {
                // Not a database this account manages.
                continue
            } catch {
                missed.append("editors’ views")
            }
        }
        return missed
    }

    /// Makes the editors' views follow the database's own access: someone who can't edit is taken out and what's
    /// posted next is locked with a new key; a new editor is let in and sent a copy.
    @discardableResult
    func syncEditorViews(of database: GroupDoc, in shown: Group) async -> Bool {
        let live = group(shown.room) ?? shown
        guard editorViewsRoom(for: database, in: live) != nil else { return true }
        let access: GroupDocAccessSnapshot
        do {
            access = try await docAccessSnapshot(database, in: live)
        } catch SharedRoomError.notAllowed {
            // Not a database this account manages.
            return true
        } catch {
            return false
        }
        guard let room = joinedEditorViews(for: database, in: live) else { return false }
        do {
            let wanted = Self.editorViewsGrants(for: access)
            let expected = try await rooms.freshMembers(of: live.room).reduce(into: [String: Int]()) { levels, member in
                let person = GroupMember(username: member.username, role: GroupRole(level: member.level) ?? .guest)
                if let level = wanted.expectedLevel(for: person) { levels[member.username.lowercased()] = level }
            }
            // First, because a room holding someone it shouldn't takes no other change.
            for person in try await rooms.freshMembers(of: room.room) {
                if let level = expected[person.username.lowercased()] {
                    if person.level > level { try await rooms.setLevel(level, for: person.username, in: room.room) }
                } else if !(await removeAndRotate(person.username.lowercased(), from: room.room)) {
                    return false
                }
            }
            let present = try await rooms.freshMembers(of: room.room).reduce(into: [String: Int]()) { $0[$1.username.lowercased()] = $1.level }
            let stored = try? await docAccessSnapshot(room, in: live)
            guard stored?.grants != wanted || present != expected else { return true }
            // Every phone ignores access that limits an admin unless the owner sent it.
            guard access.callerIsOwner || !Self.limitsAnAdmin(wanted, access.roster) else { return false }
            let reportBefore = accessReport, noticeBefore = notice
            let changed = await setDocAccess(room, grants: wanted, in: live)
            accessReport = reportBefore
            notice = noticeBefore
            guard changed else { return false }
            if !Set(expected.keys).subtracting(present.keys).isEmpty {
                try await postDocSnapshotIfPossible(room, in: group(shown.room) ?? live)
            }
            return true
        } catch {
            return false
        }
    }

    /// After a change to who can edit: one database's views, or every database's when someone's role changed.
    func syncEditorViews(after change: Bool, of database: GroupDoc? = nil, in shown: Group) async -> Bool {
        let live = group(shown.room) ?? shown
        guard ownRole(in: live)?.manages == true else { return change }
        var synced = true
        for doc in database.map({ [$0] }) ?? docs(of: live) where doc.docKind == .database {
            if !(await syncEditorViews(of: doc, in: live)) { synced = false }
        }
        if !synced, change {
            notice = "Access changed, but the editors’ views aren’t up to date yet. They will be once the group’s owner opens the database."
        }
        return change
    }
}
