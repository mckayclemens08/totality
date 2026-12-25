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
        let companion = GroupDocKind.editorViewsID(for: id, in: database.room)
        return group.docs.first { $0.docKind == .databaseViews && $0.docID == companion }
    }

    /// What the database's own access says about who gets the editors' views. Never enough by itself: see
    /// `editorViewsAudience`.
    static func editorViewsGrants(for access: GroupDocAccessSnapshot) -> GroupDocGrants {
        let editorsOnly = { (level: GroupDocAccess) -> GroupDocAccess in level == .edit ? .edit : .noAccess }
        // A level kept for someone who has left the group would be refused.
        let people = Set(access.roster.map { $0.username.lowercased() })
        return GroupDocGrants(
            roleGrants: Dictionary(uniqueKeysWithValues: GroupDocAccessSnapshot.roles.map { ($0, editorsOnly(access.access(for: $0))) }),
            userGrants: access.grants.userGrants.filter { people.contains($0.key.lowercased()) }.mapValues(editorsOnly),
            customRoles: Dictionary(uniqueKeysWithValues: access.customRoles.map { ($0.id, editorsOnly(access.access(for: $0))) })
        )
    }

    private static func canEdit(_ member: GroupMember, under grants: GroupDocGrants) -> Bool {
        (grants.expectedLevel(for: member) ?? 0) >= GroupRole.member.rawValue
    }

    static let editorViewsLate = SharedRoomError.failed("The editors’ views haven’t reached this phone yet.")
    static let editorViewsNeedAdmin = SharedRoomError.failed(editorViewsNeedAdminMessage)
    private static let editorViewsNeedAdminMessage = "Editors’ views can’t be shown until the group’s owner opens this database."
    static let editorViewsStillOpen = "Access didn’t change. The editors’ views couldn’t be updated yet. Try again."

    // MARK: - For the database's screen

    /// What a database's screen uses to read and change its editors' views. Nil for anyone who can't edit it.
    public func editorViewsStore(for database: GroupDoc, accessLevel: Int, in shown: Group) -> EditorViewsStore? {
        guard database.docKind == .database, let databaseID = database.docID, accessLevel >= GroupRole.member.rawValue else { return nil }
        let live = group(shown.room) ?? shown
        // Any admin in the database can make the editors' room: it's then theirs to let people into.
        let manages = !database.pool && ownRole(in: live)?.manages == true && accessLevel >= GroupRole.manageLevel
        // Below zero until this phone is in the room, so the screen reads again when it is.
        let changes = joinedEditorViews(for: database, in: live).map { docChanges[$0.room] ?? 0 } ?? -1
        return EditorViewsStore(
            id: GroupDocKind.editorViewsID(for: databaseID, in: database.room), canMake: manages, changes: changes,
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
        let views = try await settleEditorViews(room, of: database, in: live)
        guard !views.kept.isClosed else { throw Self.editorViewsLate }
        if views.kept.isWhole { return views.kept }
        // Nothing in it that still counts, and nothing this phone can't open: an admin's phone starts it again.
        if manages, !views.repaired.isComplete, !views.repaired.hasUncoveredGap { return nil }
        throw views.repaired.hasUncoveredGap ? Self.editorViewsLate : Self.editorViewsNeedAdmin
    }

    private func makeEditorViews(for database: GroupDoc, posts: [String], in shown: Group) async throws {
        guard let id = database.docID else { throw SharedRoomError.notAllowed }
        if editorViewsRoom(for: database, in: group(shown.room) ?? shown) == nil {
            let live = group(shown.room) ?? shown
            let access = try await docAccessSnapshot(database, in: live)
            var grants = Self.editorViewsGrants(for: access)
            guard access.callerIsOwner || !Self.limitsAnAdmin(grants, access.roster) else { throw Self.editorViewsNeedAdmin }
            // It starts with admins only. Everyone else is let in below, once the room is ready for them.
            let admins = Set(access.roster.filter { $0.role == .admin }.map { $0.username.lowercased() })
            grants.roleGrants[.member] = .noAccess
            grants.roleGrants[.guest] = .noAccess
            grants.userGrants = grants.userGrants.filter { admins.contains($0.key) }
            // Making the room is this screen's business, so a problem shows there and not as a group notice.
            let before = notice
            notice = nil
            let made = await createDocImpl(
                kind: .databaseViews, docID: GroupDocKind.editorViewsID(for: id, in: database.room), restricted: true,
                grants: grants, initialPayloads: nil, in: live
            )
            let problem = notice
            notice = before
            guard made != nil else { throw SharedRoomError.failed(problem ?? "Editors’ views aren’t ready right now. Try again.") }
            scheduleOwnedDocPoolTopUps()
        }
        // New, or left half made by a phone that stopped: let the right people in, then write it.
        let live = group(shown.room) ?? shown
        guard let room = joinedEditorViews(for: database, in: live), await syncEditorViews(of: database, in: live) else {
            throw Self.editorViewsLate
        }
        // Another phone may have written it meanwhile. What it wrote stays.
        guard try await !settleEditorViews(room, of: database, in: live).kept.isWhole else { return }
        for body in posts {
            try await checkEditorViewsAudience(room, of: database, in: live)
            try await postDocMutation(body, in: room, group: live)
        }
        unfinishedDocCopies.remove(room.room)
        pendingIncompleteDocs[room.room] = nil
    }

    // MARK: - Who may be in the room

    /// Everyone who can edit the database at this moment, by its own room: in the group, in the database, and at an
    /// editor's level there. What its access settings say doesn't count until the room agrees.
    func databaseEditors(of database: GroupDoc, in group: Group) async throws -> Set<String> {
        // Refuses a database that isn't listed, isn't this group's or was changed outside Totality.
        _ = try await readDoc(database, in: group)
        let people = Set(try await rooms.freshMembers(of: group.room).map { $0.username.lowercased() })
        return Set(try await rooms.freshMembers(of: database.room)
            .filter { $0.level >= GroupRole.member.rawValue }.map { $0.username.lowercased() }).intersection(people)
    }

    /// Nothing is read from the room or sent to it while anyone inside can't edit the database, or is about to stop
    /// being able to. Returns the database's editors.
    @discardableResult
    func checkEditorViewsAudience(_ room: GroupDoc, of database: GroupDoc, in group: Group) async throws -> Set<String> {
        let editors = try await databaseEditors(of: database, in: group)
        let held = EditorViewsHold.reading(try await rooms.historyForAccessCheck(of: room.room)).people
        let inside = try await rooms.channelOccupants(room.room).map { $0.lowercased() }
        guard editors.subtracting(held).isSuperset(of: inside) else {
            throw SharedRoomError.failed("Someone who can’t edit this database is still in the editors’ views. An admin opening it takes them out.")
        }
        return editors
    }

    struct EditorViewsAudience {
        let grants: GroupDocGrants
        /// Everyone who should be in the room, and their level there.
        let levels: [String: Int]
        let callerIsOwner: Bool
        let limitsAnAdmin: Bool
        /// False when someone may be on their way out and this phone can't read who.
        let isCertain: Bool
    }

    /// Who should be in the room right now: allowed by the database's access, really an editor in its room, and not
    /// being taken out by another admin's phone.
    func editorViewsAudience(_ room: GroupDoc, of database: GroupDoc, in group: Group) async throws -> EditorViewsAudience {
        let access = try await docAccessSnapshot(database, in: group)
        let editors = try await databaseEditors(of: database, in: group)
        let hold = EditorViewsHold.reading(try await rooms.historyForAccessCheck(of: room.room))
        var grants = Self.editorViewsGrants(for: access)
        var levels: [String: Int] = [:]
        if let owner = group.owner { levels[owner.lowercased()] = GroupRole.owner.rawValue }
        for person in access.roster {
            let handle = person.username.lowercased()
            if Self.canEdit(person, under: grants), !editors.contains(handle) || hold.people.contains(handle) {
                grants.userGrants[handle] = .noAccess
            }
            if let level = grants.expectedLevel(for: person) { levels[handle] = level }
        }
        return EditorViewsAudience(grants: grants, levels: levels, callerIsOwner: access.callerIsOwner,
                                   limitsAnAdmin: Self.limitsAnAdmin(grants, access.roster), isCertain: hold.isKnown)
    }

    private static func limitsAnAdmin(_ grants: GroupDocGrants, _ roster: [GroupMember]) -> Bool {
        roster.contains { $0.role == .admin && !canEdit($0, under: grants) }
    }

    // MARK: - What counts in the room

    struct EditorViewsRead {
        /// What people who can edit the database now have posted. Anyone else's post is a gap, which only a later
        /// copy from an admin covers.
        var kept: GroupDocReplay
        /// The same with those posts left out and no gap: what an admin's copy says when nobody has vouched for them.
        var repaired: GroupDocReplay
    }

    static func editorViews(_ replay: GroupDocReplay, from editors: Set<String>, docID: UUID?) -> EditorViewsRead {
        func reading(gap: Bool) -> GroupDocReplay {
            let events = replay.sanitizedHistory.events.compactMap { event -> SharedRoomEvent? in
                guard case .post(let id, let sender, let date, let body) = event, !editors.contains(sender.lowercased()) else { return event }
                return gap && postKind(body) != "askForCopy" ? .unreadable(id: id, sender: sender, date: date) : nil
            }
            var history = SharedRoomHistory(events: events, members: replay.sanitizedHistory.members, isEncrypted: true)
            history.reachedStart = replay.sanitizedHistory.reachedStart
            history.messageTypes = replay.sanitizedHistory.messageTypes
            // The room's settings and levels passed when it was first read.
            return GroupDocReplay.replay(history, expectedDocID: docID, validatePowerSettings: { _ in true }, validateRoles: { _, _ in true })
        }
        return EditorViewsRead(kept: reading(gap: true), repaired: reading(gap: false))
    }

    private static func postKind(_ body: String) -> String? {
        struct Kind: Decodable { let kind: String? }
        return (try? JSONDecoder().decode(Kind.self, from: Data(body.utf8)))?.kind
    }

    /// Whether other people have changed the views since an admin last sent a copy. A copy keeps what they saved after
    /// they stop being editors. Only the owner's always counts, so the owner sends one of their own.
    static func editorViewsNeedCopy(_ history: SharedRoomHistory, own: String, isOwner: Bool) -> Bool {
        let admins = Set(history.members.filter { $0.level >= GroupRole.manageLevel }.map { $0.username.lowercased() })
        var needed = false
        for case .post(_, let name, _, let body) in history.events {
            let sender = name.lowercased()
            switch postKind(body) {
            case "snapshot" where sender == own || (!isOwner && admins.contains(sender)): needed = false
            case "snapshot", "doc", "dbView", "dbRemoveView": if sender != own { needed = true }
            default: break
            }
        }
        return needed
    }

    private func readEditorViews(_ room: GroupDoc, of database: GroupDoc, in group: Group) async throws -> EditorViewsRead {
        let editors = try await checkEditorViewsAudience(room, of: database, in: group)
        do {
            return Self.editorViews(try await readDoc(room, in: group).replay, from: editors, docID: room.docID)
        } catch SharedRoomError.failed(GroupDocReplay.voidMessage) {
            throw Self.editorViewsNeedAdmin
        }
    }

    /// Reads the room. An admin's phone also sends a copy where one is needed, and an editor's asks for one.
    private func settleEditorViews(_ room: GroupDoc, of database: GroupDoc, in group: Group) async throws -> EditorViewsRead {
        let views = try await readEditorViews(room, of: database, in: group)
        guard !views.kept.isClosed, let own = await resolvedOwnUsername()?.lowercased(),
              let level = views.kept.sanitizedHistory.members.first(where: { $0.username.lowercased() == own && !$0.isInvited })?.level
        else { return views }
        let waiting = Self.waitingForCopy(views.kept.sanitizedHistory)
        if views.kept.isWhole { askedForDocCopy.remove(room.room) }
        if level >= GroupRole.manageLevel, let host = docHosts[.databaseViews] {
            let source = views.kept.isWhole ? views.kept : views.repaired
            let isNeeded = !views.kept.isWhole || !waiting.subtracting([own]).isEmpty || unfinishedDocCopies.contains(room.room)
                || Self.editorViewsNeedCopy(views.kept.sanitizedHistory, own: own, isOwner: own == group.owner?.lowercased())
            if source.isWhole {
                guard isNeeded else { return views }
                let payloads = try host.snapshotPayloads(room: room.room, replay: source)
                // One that stopped partway is sent whole again.
                unfinishedDocCopies.insert(room.room)
                for payload in payloads {
                    try await checkEditorViewsAudience(room, of: database, in: group)
                    try await rooms.post(payload, msgtype: SharedRoomMarker.groupDoc.messageType, to: room.room)
                }
                unfinishedDocCopies.remove(room.room)
                return try await readEditorViews(room, of: database, in: group)
            }
        }
        if views.kept.hasUncoveredGap, level >= GroupRole.member.rawValue, !waiting.contains(own), askedForDocCopy.insert(room.room).inserted {
            do {
                try await rooms.post(#"{"v":1,"kind":"askForCopy"}"#, msgtype: SharedRoomMarker.groupDoc.messageType, to: room.room)
            } catch {
                askedForDocCopy.remove(room.room)
            }
        }
        return views
    }

    /// The same when the group's docs load, so a copy doesn't wait for the database to be opened.
    func settleEditorViews(_ room: GroupDoc, in group: Group) async {
        guard let database = docs(of: group).first(where: { editorViewsRoom(for: $0, in: group)?.room == room.room }) else { return }
        _ = try? await settleEditorViews(room, of: database, in: group)
    }

    // MARK: - Keeping the room to editors

    /// Before someone loses editing, takes them out of the editors' views and locks what's posted next with a new
    /// key. It goes first, so a change that stops halfway never leaves them inside, and it tells other admins' phones
    /// not to let them back in meanwhile. False if they may still be in. `releaseEditorViews` ends it.
    func closeEditorViews(of database: GroupDoc, to isLeaving: (GroupMember) -> Bool, in shown: Group) async -> Bool {
        let live = group(shown.room) ?? shown
        guard let room = editorViewsRoom(for: database, in: live), rooms.membership(in: room.room) == .joined,
              !mismatched.contains(Self.docPair(live.room, room)) else { return true }
        guard joinedEditorViews(for: database, in: live) != nil,
              let roster = try? await rooms.freshMembers(of: live.room),
              let inside = try? await rooms.freshMembers(of: room.room).map({ $0.username.lowercased() }) else { return false }
        let editors = (try? await databaseEditors(of: database, in: live)) ?? []
        let leaving = roster.filter { member in
            let handle = member.username.lowercased(), person = live.member(member)
            return person.role != .owner && (inside.contains(handle) || editors.contains(handle)) && isLeaving(person)
        }.map { $0.username.lowercased() }
        guard !leaving.isEmpty else { return true }
        let hold = EditorViewsHold(id: UUID(), people: leaving.sorted())
        editorViewsHolds[room.room, default: []].append(hold.id)
        do {
            try await rooms.post(hold.encoded(), msgtype: SharedRoomMarker.groupDoc.messageType, to: room.room)
        } catch {
            return false
        }
        for handle in leaving {
            guard await removeAndRotate(handle, from: room.room) else { return false }
        }
        // While what they saved still counts, a copy keeps it. They're out already, so a change that can wait does until
        // the copy is sent. Views that count for nothing until the owner opens them have nothing to keep.
        unfinishedDocCopies.insert(room.room)
        do {
            let views = try await settleEditorViews(room, of: database, in: live)
            // Part of the history can't be opened here, so no copy went out and another admin's phone was asked for one. The
            // change waits for it once. It doesn't wait for ever: taking someone's editing away matters more.
            if views.kept.isClosed || !unfinishedDocCopies.contains(room.room) {
                waitedForEditorViewsCopy.remove(room.room)
            } else if waitedForEditorViewsCopy.insert(room.room).inserted {
                return false
            }
        } catch SharedRoomError.failed(Self.editorViewsNeedAdminMessage) {
        } catch {
            return false
        }
        return true
    }

    /// The change is made, or didn't happen: the database's own room decides again.
    func releaseEditorViews(in group: Group) async {
        for doc in group.docs {
            for id in editorViewsHolds.removeValue(forKey: doc.room) ?? [] {
                // One that can't be sent runs out by itself.
                guard let body = try? EditorViewsHold(id: id, people: []).encoded() else { continue }
                try? await rooms.post(body, msgtype: SharedRoomMarker.groupDoc.messageType, to: doc.room)
            }
        }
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

    /// Makes the room hold the people who can edit the database now: someone who can't is taken out and what's posted
    /// next is locked with a new key; a new editor is let in and sent a copy. It also finishes a room whose making
    /// stopped partway, which no other change would take.
    @discardableResult
    func syncEditorViews(of database: GroupDoc, in shown: Group) async -> Bool {
        let live = group(shown.room) ?? shown
        guard editorViewsRoom(for: database, in: live) != nil else { return true }
        do {
            _ = try await docAccessSnapshot(database, in: live)
        } catch SharedRoomError.notAllowed {
            // Not a database this account manages.
            return true
        } catch {
            return false
        }
        guard let room = joinedEditorViews(for: database, in: live) else { return false }
        do {
            let groupHistory = try await rooms.historyForAccessCheck(of: live.room)
            guard let fresh = readGroup(groupHistory, room: live.room), !fresh.listingIncomplete else { return false }
            let audience = try await editorViewsAudience(room, of: database, in: fresh)
            let owner = fresh.owner?.lowercased()
            for person in try await rooms.freshMembers(of: room.room) where person.username.lowercased() != owner {
                if let level = audience.levels[person.username.lowercased()] {
                    if person.level > level { try await rooms.setLevel(level, for: person.username, in: room.room) }
                } else if !(await removeAndRotate(person.username.lowercased(), from: room.room)) {
                    return false
                }
            }
            var present = try await rooms.freshMembers(of: room.room).reduce(into: [String: Int]()) { $0[$1.username.lowercased()] = $1.level }
            // The owner made the room and is always in it.
            if let owner { present[owner] = GroupRole.owner.rawValue }
            let history = try await rooms.historyForAccessCheck(of: room.room)
            let state = GroupDocRoomState.reading(room: room.room, history: history, in: fresh, doc: room)
            // A phone that stopped after letting someone in never told them what the room is.
            let isTold = Self.hasToldEveryone(history)
            guard state.grants != audience.grants || present != audience.levels || !isTold else { return true }
            // Every phone ignores access that limits an admin unless the owner sent it.
            guard audience.isCertain, audience.callerIsOwner || !audience.limitsAnAdmin else { return false }
            // Before anyone comes in, the room says who may.
            if state.grants != audience.grants {
                if state.grants == nil { try await rooms.rotateSession(in: room.room) }
                try await rooms.post(GroupDocGrantsPost(grants: audience.grants).encoded(), msgtype: SharedRoomMarker.groupDoc.messageType, to: room.room)
            }
            var isDone = true, added = false
            for (handle, level) in audience.levels.sorted(by: { $0.key < $1.key }) where present[handle] != level {
                // Asked again each time, before and after: another admin's phone may be taking this person out.
                guard try await mayEnterEditorViews(handle, room, of: database, in: fresh) else { isDone = false; continue }
                if let held = present[handle] {
                    // Only the owner's phone can raise someone. Until it does, they see the views and can't change them.
                    if !audience.callerIsOwner, held < level { continue }
                    try await rooms.setLevel(level, for: handle, in: room.room)
                    continue
                }
                try await rooms.invite(handle, level: level, to: room.room)
                guard (try? await mayEnterEditorViews(handle, room, of: database, in: fresh)) == true else {
                    _ = await removeAndRotate(handle, from: room.room)
                    isDone = false
                    continue
                }
                added = true
            }
            if added || !isTold {
                // Someone new can't open anything from before they came in, so they're told again whose room it is and
                // who may be in it, and sent a copy.
                try await rooms.post(GroupPost.docBinding(to: live.room).encoded(), msgtype: SharedRoomMarker.group.messageType, to: room.room)
                try await rooms.post(GroupDocGrantsPost(grants: audience.grants).encoded(), msgtype: SharedRoomMarker.groupDoc.messageType, to: room.room)
                unfinishedDocCopies.insert(room.room)
                _ = try await settleEditorViews(room, of: database, in: fresh)
            }
            return isDone
        } catch {
            return false
        }
    }

    /// Whether an admin has said whose room it is, and who may be in it, since anyone last came in.
    private static func hasToldEveryone(_ history: SharedRoomHistory) -> Bool {
        let admins = Set(history.members.filter { $0.level >= GroupRole.manageLevel }.map { $0.username.lowercased() })
        var isBound = false, hasGrants = false
        for event in history.events {
            switch event {
            case .roles: (isBound, hasGrants) = (false, false)
            case .post(_, let sender, _, let body) where admins.contains(sender.lowercased()):
                if GroupPost.decode(body)?.kind == .binding { isBound = true }
                if GroupDocGrantsPost.decode(body) != nil { hasGrants = true }
            default: break
            }
        }
        return isBound && hasGrants
    }

    private func mayEnterEditorViews(_ handle: String, _ room: GroupDoc, of database: GroupDoc, in group: Group) async throws -> Bool {
        let audience = try await editorViewsAudience(room, of: database, in: group)
        return audience.isCertain && audience.levels[handle] != nil
    }

    /// After a change to who can edit: one database's views, or every database's when someone's role changed.
    func syncEditorViews(after change: Bool, of database: GroupDoc? = nil, in shown: Group) async -> Bool {
        let live = group(shown.room) ?? shown
        await releaseEditorViews(in: live)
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

extension GroupDocReplay {
    /// All of it is here and nothing is missing.
    var isWhole: Bool { isComplete && !hasUncoveredGap && !isVoided }
}

/// An admin's phone is taking these people out of a database's editors' views, so no other admin's lets them back in
/// until it's done. Posted in the views' own encrypted room. With nobody named, it's over.
struct EditorViewsHold: Codable, Equatable {
    var v = 1
    var kind = "viewsHold"
    var id: UUID
    var people: [String]

    /// How long one counts if the phone that posted it never finishes.
    static let lifetime: TimeInterval = 10 * 60

    init(id: UUID, people: [String]) {
        self.id = id
        self.people = people
    }

    func encoded() throws -> String { String(decoding: try JSONEncoder().encode(self), as: UTF8.self) }

    /// Everyone on their way out. Not known when an admin just posted something this phone can't open.
    static func reading(_ history: SharedRoomHistory, now: Date = .now) -> (people: Set<String>, isKnown: Bool) {
        var levels: [String: Int] = [:]
        var holds: [UUID: Set<String>] = [:]
        var isKnown = true
        func isRecentFromAnAdmin(_ sender: String, _ date: Date) -> Bool {
            let level = levels[sender] ?? levels.first { $0.key.lowercased() == sender.lowercased() }?.value ?? 0
            return level >= GroupRole.manageLevel && now.timeIntervalSince(date) < lifetime
        }
        for (index, event) in history.events.enumerated() {
            switch event {
            case .roles(let next): levels = index == 0 ? history.groupOpening(next) : next
            case .post(_, let sender, let date, let body):
                guard isRecentFromAnAdmin(sender, date), body.contains("viewsHold"),
                      let hold = try? JSONDecoder().decode(Self.self, from: Data(body.utf8)), hold.v == 1, hold.kind == "viewsHold" else { continue }
                holds[hold.id] = Set(hold.people.map { $0.lowercased() })
            case .unreadable(_, let sender, let date):
                if isRecentFromAnAdmin(sender, date) { isKnown = false }
            }
        }
        return (holds.values.reduce(into: Set<String>()) { $0.formUnion($1) }, isKnown)
    }
}
