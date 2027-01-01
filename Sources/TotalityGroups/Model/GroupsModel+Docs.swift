import Foundation
import TotalityCore

extension GroupsModel {
    func uncheckedInheritedOrPoolDocs(in group: Group, forLevel level: Int) -> [GroupDoc] {
        var roomsToCheck: [GroupDoc] = []
        if level >= GroupRole.manageLevel {
            roomsToCheck += group.docPool
        }
        if level >= GroupRole.member.rawValue {
            roomsToCheck += group.docs.filter { !$0.restricted }
        }
        return roomsToCheck.filter {
            !verified.contains(Self.docPair(group.room, $0)) && !mismatched.contains(Self.docPair(group.room, $0))
        }
    }

    func uncheckedDocsForRemoval(in group: Group) -> [GroupDoc] {
        (group.docs + group.docPool).filter {
            !verified.contains(Self.docPair(group.room, $0)) && !mismatched.contains(Self.docPair(group.room, $0))
        }
    }

    func uncheckedRetiredDocs(in group: Group) -> [GroupDoc] {
        group.retiredDocs.filter {
            !group.emptiedRooms.contains($0.room)
                && !verified.contains(Self.docPair(group.room, $0))
                && !mismatched.contains(Self.docPair(group.room, $0))
        }
    }

    func retiredDocs(of group: Group) -> [GroupDoc] {
        group.retiredDocs.filter { verified.contains(Self.docPair(group.room, $0)) }
    }

    func recheckDocs(_ group: Group) async -> (unknown: [GroupDoc], bound: [GroupDoc]) {
        var unknown: [GroupDoc] = []
        var nowBound: [GroupDoc] = []
        for doc in group.docs + group.docPool + group.retiredDocs
        where (rooms.membership(in: doc.room) == .joined || rooms.membership(in: doc.room) == .invited)
            && !verified.contains(Self.docPair(group.room, doc)) {
            switch await docBinding(doc, in: group) {
            case .bound: nowBound.append(doc)
            case .unknown: unknown.append(doc)
            case .notBound: break
            }
        }
        return (unknown, nowBound)
    }

    func revokePoolRooms(_ handle: String, in group: Group) async -> [String] {
        var missed = uncheckedRetiredDocs(in: group).filter(\.pool).map { _ in "doc pool" }
        for pool in poolDocs(of: group) + retiredDocs(of: group).filter(\.pool) {
            if !(await removeAndRotate(handle, from: pool.room)) {
                missed.append("doc pool (access not revoked)")
            }
        }
        return missed
    }

    /// Ensures a demoted admin never retains `>= 75` (or exceeds their new grant) inside any restricted doc room.
    func capRestrictedAdminDocs(_ handle: String, to role: GroupRole, in group: Group) async -> [String] {
        var missed: [String] = []
        for doc in group.docs where doc.restricted {
            switch await rooms.isDocRoom(doc.room) {
            case false?:
                continue
            case nil:
                missed.append("doc \(doc.room)")
                continue
            case true?:
                break
            }
            let history: SharedRoomHistory
            do {
                history = try await rooms.historyForAccessCheck(of: doc.room)
            } catch {
                missed.append("doc \(doc.room)")
                continue
            }
            let state = GroupDocRoomState.reading(room: doc.room, history: history, in: group, doc: doc)
            switch state.binding {
            case .notBound:
                continue
            case .unknown:
                missed.append("doc \(doc.room)")
                continue
            case .bound:
                break
            }
            guard !state.isVoided, let grants = state.grants,
                  let docMembers = try? await rooms.freshMembers(of: doc.room) else {
                missed.append("doc \(doc.room)")
                continue
            }
            guard let existing = docMembers.first(where: { $0.username.lowercased() == handle }) else { continue }
            let targetMember = GroupMember(username: existing.username, role: role)
            if let targetLevel = grants.expectedLevel(for: targetMember) {
                if existing.level > targetLevel {
                    do {
                        try await rooms.setLevel(targetLevel, for: existing.username, in: doc.room)
                    } catch {
                        missed.append("doc \(doc.room)")
                    }
                }
            } else if !(await removeAndRotate(handle, from: doc.room)) {
                missed.append("doc \(doc.room)")
            }
        }
        return missed
    }

    /// Sends the whole doc again. False when this phone can't: it doesn't have all of it either.
    @discardableResult
    func postDocSnapshotIfPossible(_ doc: GroupDoc, in group: Group) async throws -> Bool {
        // Editors' views have a stricter check of who's there, in `settleEditorViews`.
        guard let docKind = doc.docKind, !docKind.isCompanion, let host = docHosts[docKind] else { return false }
        let history = try await rooms.historyForAccessCheck(of: doc.room)
        let state = GroupDocRoomState.reading(room: doc.room, history: history, in: group, doc: doc)
        guard !state.isVoided, !state.hasUncoveredGap, state.isComplete else { return false }
        let own = await resolvedOwnUsername()?.lowercased()
        let ownerCopy = docKind == .reader && own != nil && own == group.owner?.lowercased()
        let payloads = try Self.docCopy(host, room: doc.room, replay: state.replay, ownerCopy: ownerCopy)
        for payload in payloads {
            try await rooms.post(payload, msgtype: SharedRoomMarker.groupDoc.messageType, to: doc.room)
        }
        return !payloads.isEmpty
    }

    /// Only the owner can vouch for another person's name. Send marks before the
    /// last snapshot part, so a failed post leaves the copy request outstanding.
    static func docCopy(_ host: any GroupDocHosting, room: String, replay: GroupDocReplay, ownerCopy: Bool) throws -> [String] {
        guard ownerCopy else { return try host.snapshotPayloads(room: room, replay: replay) }
        let posts = try host.handoverPayloads(room: room, replay: replay)
        guard let last = posts.lastIndex(where: { !GroupDocMarkKind.isMark($0) }) else { return [] }
        return Array(posts[..<last]) + Array(posts.dropFirst(last + 1)) + [posts[last]]
    }

    /// An admin can answer while the owner is away. The owner's next visit
    /// supplies the missing attribution once, even if the request was cleared.
    static func needsOwnerMarks(_ history: SharedRoomHistory, owner: String) -> Bool {
        struct Kind: Decodable { let kind: String }
        var adminCopy = false
        for case .post(_, let sender, _, let body) in history.events.reversed() {
            if adminCopy {
                if GroupDocMarkKind.isMark(body) { return true }
            } else if (try? JSONDecoder().decode(Kind.self, from: Data(body.utf8)))?.kind == "snapshot" {
                if sender.lowercased() == owner.lowercased() { return false }
                adminCopy = true
            }
        }
        return false
    }

    /// Who asked for a copy of the doc since the last one was sent.
    static func waitingForCopy(_ history: SharedRoomHistory) -> Set<String> {
        struct Kind: Decodable { var kind: String?; var copy: CopyPart? }
        var waiting = Set<String>()
        for case .post(_, let sender, _, let body) in history.events {
            let post = try? JSONDecoder().decode(Kind.self, from: Data(body.utf8))
            switch post?.kind {
            case "askForCopy": waiting.insert(sender.lowercased())
            case "snapshot" where post?.copy?.isLast != false, "dbRows" where post?.copy?.isLast == true: waiting.removeAll()
            default: break
            }
        }
        return waiting
    }

    /// When this person's phone asked for the copy it's still waiting for.
    static func askedForCopy(_ history: SharedRoomHistory, by own: String) -> Date? {
        guard waitingForCopy(history).contains(own.lowercased()) else { return nil }
        struct Kind: Decodable { var kind: String? }
        for case .post(_, let sender, let date, let body) in history.events.reversed()
        where sender.lowercased() == own.lowercased() && (try? JSONDecoder().decode(Kind.self, from: Data(body.utf8)))?.kind == "askForCopy" {
            return date
        }
        return nil
    }

    /// Someone whose phone never got the key to a doc's first posts can't read any of it. Their phone asks for
    /// a copy, and an admin's or the owner's sends one: the replay takes a copy from nobody else after a gap.
    func settleDocCopy(_ doc: GroupDoc, state: GroupDocRoomState, own: String?, in group: Group) async -> GroupDocRoomState {
        guard let own = own?.lowercased(), !state.isVoided, !state.isClosed,
              let level = state.sanitizedHistory.members.first(where: { $0.username.lowercased() == own && !$0.isInvited })?.level
        else { return state }
        let waiting = Self.waitingForCopy(state.sanitizedHistory)
        if state.isComplete, !state.hasUncoveredGap {
            // A later gap may be asked about again.
            askedForDocCopy.remove(doc.room)
            // One that stopped partway is sent whole again: the first part alone reads as answered.
            let missingMarks = doc.docKind == .reader && own == group.owner?.lowercased()
                && Self.needsOwnerMarks(state.sanitizedHistory, owner: own)
            guard level >= GroupRole.manageLevel,
                  missingMarks || !waiting.subtracting([own]).isEmpty || unfinishedDocCopies.contains(doc.room) else { return state }
            unfinishedDocCopies.insert(doc.room)
            if (try? await postDocSnapshotIfPossible(doc, in: group)) == true { unfinishedDocCopies.remove(doc.room) }
        } else {
            guard level >= 50, state.hasUncoveredGap, !waiting.contains(own), askedForDocCopy.insert(doc.room).inserted else { return state }
            do {
                try await rooms.post(#"{"v":1,"kind":"askForCopy"}"#, msgtype: SharedRoomMarker.groupDoc.messageType, to: doc.room)
            } catch {
                askedForDocCopy.remove(doc.room)
            }
        }
        return (try? await readDoc(doc, in: group)) ?? state
    }

    // MARK: - Pool top-up and claims

    /// Schedules background pool top-up for groups this device owns when their pool has fewer than two rooms.
    func scheduleOwnedDocPoolTopUps() {
        guard !closed, rooms.unavailableReason == nil, poolTopUpTask == nil else { return }
        let targets = groups.filter { group in
            ownRole(in: group) == .owner
                && !stale.contains(group.room)
                && !group.listingIncomplete
                && poolDocs(of: group).count < 2
        }
        guard !targets.isEmpty else { return }
        poolTopUpTask = Task.detached(priority: .utility) { [weak self] in
            await self?.runOwnedDocPoolTopUps(targets)
        }
    }

    /// Tops up the doc pool for `shown` off the main thread work path when owned by this device.
    public func ensureDocPoolTopUp(in shown: Group) {
        #if DEBUG
        if debugDocs { return }
        #endif
        guard !closed, !isWorking, rooms.unavailableReason == nil else { return }
        let live = group(shown.room) ?? shown
        guard ownRole(in: live) == .owner,
              !stale.contains(live.room),
              !live.listingIncomplete,
              poolDocs(of: live).count < 2,
              !toppingUpPoolRooms.contains(live.room),
              poolTopUpTask == nil else { return }
        poolTopUpTask = Task.detached(priority: .utility) { [weak self] in
            await self?.runOwnedDocPoolTopUps([live])
        }
    }

    private func runOwnedDocPoolTopUps(_ targets: [Group]) async {
        defer { poolTopUpTask = nil }
        for target in targets {
            guard !Task.isCancelled, !closed, !isWorking, rooms.unavailableReason == nil else { return }
            let live = group(target.room) ?? target
            guard ownRole(in: live) == .owner, poolDocs(of: live).count < 2 else { continue }
            _ = await topUpDocPoolImpl(in: live, markWorking: false)
        }
    }

    /// Owner only, whenever who's in the group changed: gives people in a doc what they should have by now. An admin's phone can let
    /// someone into a doc, but only its maker's can let them comment or edit.
    func scheduleDocLevels() {
        guard !closed, rooms.unavailableReason == nil, docLevelsTask == nil else { return }
        let targets = groups.filter { ownRole(in: $0) == .owner && !stale.contains($0.room) && !$0.listingIncomplete }
            .map { group in
                let people = Self.levels(in: group)
                return (group, people, docs(of: group).filter {
                    $0.docKind?.isCompanion != true && (levelledDocs[$0.room] != people || uncheckedRaises[$0.room] != nil)
                })
            }
            .filter { !$0.2.isEmpty }
        guard !targets.isEmpty else { return }
        docLevelsTask = Task { [weak self] in
            for (group, people, docs) in targets {
                for doc in docs {
                    guard let self, !Task.isCancelled, !closed else { return }
                    if await raiseDocLevels(doc, in: group) { levelledDocs[doc.room] = people }
                }
            }
            self?.docLevelsTask = nil
        }
    }

    private static func levels(in group: Group) -> Int {
        var hasher = Hasher()
        for member in group.members.sorted(by: { $0.username < $1.username }) {
            hasher.combine(member.username)
            hasher.combine(member.role)
        }
        // What a custom role gives in docs can change with nobody's own level changing.
        hasher.combine(group.roles.revision)
        hasher.combine(group.docDefault)
        return hasher.finalize()
    }

    /// Only ever raises, and only up to what the group or the doc's own access says now. The access is read again right
    /// before each change and once after, so one made on another device in between wins. False to try again later.
    func raiseDocLevels(_ doc: GroupDoc, in shown: Group) async -> Bool {
        // A change made here meanwhile may be lowering someone, and what's read below would undo it.
        let started = workCount
        guard !isWorking, !settlingRoles else { return false }
        do {
            // Before anything new, so a change that keeps failing never holds up taking something back.
            guard try await settleRaises(doc, in: shown, started: started) else { return false }
            let first = try await raisableDocLevels(doc, in: shown)
            guard first?.isEmpty == false else { return first != nil }
            var inside = try await rooms.freshMembers(of: doc.room)
            for person in inside {
                let handle = person.username.lowercased()
                guard let level = first?[handle], person.level < level else { continue }
                guard let now = try await raisableDocLevels(doc, in: shown) else { return false }
                guard let level = now[handle], person.level < level else { continue }
                guard !isWorking, !settlingRoles, workCount == started, !closed else { return false }
                uncheckedRaises[doc.room, default: [:]][handle] = level
                do {
                    try await rooms.setLevel(level, for: person.username, in: doc.room)
                } catch {
                    // One that didn't go through isn't this phone's to take back: someone else may give the same later.
                    var refused = false
                    if case .notAllowed = error as? SharedRoomError { refused = true }
                    if !refused, let now = try? await rooms.freshMembers(of: doc.room) {
                        refused = now.first { $0.username.lowercased() == handle }?.level != level
                    }
                    if refused {
                        uncheckedRaises[doc.room]?[handle] = nil
                        if uncheckedRaises[doc.room]?.isEmpty == true { uncheckedRaises[doc.room] = nil }
                    }
                    throw error
                }
            }
            guard try await settleRaises(doc, in: shown, started: started) else { return false }
            inside = try await rooms.freshMembers(of: doc.room)
            guard let first else { return false }
            // Someone still on their way in is looked at again.
            return Set(first.keys).isSubset(of: inside.map { $0.username.lowercased() })
        } catch {
            return false
        }
    }

    /// Checks what this phone gave people in a doc against its access now, and takes back what's over it. What was given is
    /// remembered until that could be read, however long it takes and across a restart. False to try again later.
    private func settleRaises(_ doc: GroupDoc, in shown: Group, started: Int) async throws -> Bool {
        guard let raised = uncheckedRaises[doc.room] else { return true }
        let inside = try await rooms.freshMembers(of: doc.room)
        guard try await allowedDocLevels(doc, in: shown) != nil else { return false }
        var tookBack = false, left: [String: Int] = [:]
        for person in inside {
            let handle = person.username.lowercased()
            guard let given = raised[handle], person.level == given else { continue }
            // Read after seeing what they hold, so access someone else just gave them counts.
            guard let allowed = try await allowedDocLevels(doc, in: shown) else { return false }
            let level = allowed[handle] ?? 0
            guard given > level else { continue }
            // Looked at again right before, since someone else may have changed it while the others were being settled.
            let now = try await rooms.freshMembers(of: doc.room).first { $0.username.lowercased() == handle }
            guard now?.level == given else { return false }
            guard !isWorking, !settlingRoles, workCount == started, !closed else { return false }
            // One that fails is kept for next time and doesn't stop the others.
            do { try await rooms.setLevel(level, for: person.username, in: doc.room) } catch { left[handle] = given }
            tookBack = true
        }
        uncheckedRaises[doc.room] = left.isEmpty ? nil : left
        return !tookBack
    }

    /// What a doc's access allows each person now, whoever set it and even when someone holds more than that. Nil when
    /// it can't be told, which is never a reason to take anything away.
    private func allowedDocLevels(_ doc: GroupDoc, in shown: Group) async throws -> [String: Int]? {
        let groupHistory = try await rooms.historyForAccessCheck(of: shown.room)
        guard let group = readGroup(groupHistory, room: shown.room), !group.listingIncomplete, !group.roles.isIncomplete,
              group.handover?.isCopying(at: .now) != true,
              let own = await rooms.ownUsername, group.role(of: own) == .owner,
              let live = group.docs.first(where: { $0.room == doc.room }), !live.pool else { return nil }
        let history = try await rooms.historyForAccessCheck(of: live.room)
        let state = GroupDocRoomState.reading(room: live.room, history: history, in: group, doc: live)
        guard state.binding == .bound, !live.restricted || state.grants != nil else { return nil }
        // Someone on their way out has nothing here.
        let roster = try await rooms.freshMembers(of: group.room).map(group.member).filter { !group.roles.isLeaving($0.username.lowercased()) }
        return expectedDocLevels(for: roster, in: live.room, restricted: live.restricted, grants: state.grants, docDefault: group.docDefault)
    }

    /// What everyone but the owner may be raised to in a doc, from access the owner set or the doc started with. Empty when
    /// there's nobody to raise, nil when it can't be read now.
    private func raisableDocLevels(_ doc: GroupDoc, in shown: Group) async throws -> [String: Int]? {
        let history = try await rooms.historyForAccessCheck(of: shown.room)
        guard let group = readGroup(history, room: shown.room), !group.listingIncomplete, !group.roles.isIncomplete,
              group.handover?.isCopying(at: .now) != true,
              let own = await rooms.ownUsername, group.role(of: own) == .owner else { return nil }
        guard let live = group.docs.first(where: { $0.room == doc.room }), !live.pool else { return [:] }
        let state: GroupDocRoomState
        // Someone holds more in it than its list says. That may be this phone's doing: see `uncheckedRaises`.
        do { state = try await readDoc(live, in: group) } catch SharedRoomError.failed(GroupDocReplay.voidMessage) { return nil }
        guard !live.restricted || state.grants != nil else { return nil }
        // Someone on their way out is raised nowhere.
        let roster = try await rooms.freshMembers(of: group.room).map(group.member).filter {
            !group.roles.isLeaving($0.username.lowercased()) && group.ownerRaises($0, in: live, grantsAreFirstOrOwners: state.grantsAreFirstOrOwners)
        }
        var expected = expectedDocLevels(for: roster, in: live.room, restricted: live.restricted, grants: state.grants, docDefault: group.docDefault)
        expected[own.lowercased()] = nil
        return expected
    }

    /// Owner only: keeps up to two unclaimed doc pool rooms per group, holding only the owner and current admins.
    @discardableResult
    public func topUpDocPool(in shown: Group) async -> Bool {
        await topUpDocPoolImpl(in: shown, markWorking: true)
    }

    private func topUpDocPoolImpl(in shown: Group, markWorking: Bool) async -> Bool {
        guard !isWorking, !closed, !toppingUpPoolRooms.contains(shown.room), rooms.unavailableReason == nil else { return false }
        if markWorking { isWorking = true }
        toppingUpPoolRooms.insert(shown.room)
        defer {
            toppingUpPoolRooms.remove(shown.room)
            if markWorking { isWorking = false }
        }
        do {
            let pubHistory = try await rooms.publicationHistory(of: shown.room)
            guard pubHistory.isEncrypted, pubHistory.reachedStart,
                  let group = readGroup(pubHistory, room: shown.room), !group.listingIncomplete,
                  let own = await rooms.ownUsername,
                  group.role(of: own) == .owner else {
                notice = "Only the group's owner can prepare doc rooms."
                return false
            }

            var livePoolCount = 0
            for pool in group.docPool where !group.removedRooms.contains(pool.room) {
                if await docBinding(pool, in: group) == .bound {
                    livePoolCount += 1
                }
            }
            var nextOrder = (group.docPool.map(\.order).max() ?? group.docs.map(\.order).max() ?? -1) + 1
            while livePoolCount < 2 {
                guard !Task.isCancelled, !closed else { return false }
                let currentMembers = try await rooms.freshMembers(of: group.room)
                let admins = Dictionary(
                    currentMembers
                        .filter { $0.level >= GroupRole.manageLevel && $0.username.lowercased() != own.lowercased() }
                        .map { ($0.username, GroupRole.admin.rawValue) },
                    uniquingKeysWith: { first, _ in first }
                )
                let room = try await rooms.create(.doc, inviting: admins)
                // Verify no admin lost admin role while room creation was in flight.
                let latestMembers = try await rooms.freshMembers(of: group.room)
                let stillAdmins = Set(latestMembers.filter { $0.level >= GroupRole.manageLevel }.map { $0.username.lowercased() })
                for admin in admins.keys where !stillAdmins.contains(admin.lowercased()) {
                    guard await removeAndRotate(admin.lowercased(), from: room) else {
                        notice = "Couldn’t remove a demoted admin from a new doc room. Try again."
                        return false
                    }
                }
                try await rooms.post(GroupPost.docBinding(to: group.room).encoded(), msgtype: SharedRoomMarker.group.messageType, to: room)
                try await rooms.post(GroupPost.docPool(room, order: nextOrder).encoded(), to: group.room)
                nextOrder += 1
                livePoolCount += 1
            }
            _ = await refresh(checking: nil)
            return true
        } catch {
            notice = Self.describe(error)
            return false
        }
    }

    /// Owner or admin: claims an unclaimed pool room against fresh `publicationHistory` (first in timeline order wins),
    /// then invites the audience, verifies occupants, rotates the Megolm session, and writes initial payloads.
    public func createDoc(
        kind: GroupDocKind,
        restricted: Bool = false,
        grants: GroupDocGrants? = nil,
        initialPayloads: (@MainActor (UUID) async throws -> [String])? = nil,
        in shown: Group
    ) async -> String? {
        await createDocImpl(
            kind: kind,
            docID: nil,
            restricted: restricted,
            grants: grants,
            initialPayloads: initialPayloads,
            in: shown
        )
    }

    func createDocImpl(
        kind: GroupDocKind,
        docID preferredDocID: UUID?,
        restricted: Bool,
        grants: GroupDocGrants?,
        initialPayloads: (@MainActor (UUID) async throws -> [String])?,
        isAnotherTry: Bool = false,
        lostConnection: (() -> Void)? = nil,
        in shown: Group
    ) async -> String? {
        guard !isWorking, !closed, !waitsForCopy(shown) else { return nil }
        isWorking = true
        defer { isWorking = false }
        let looked = AccessLook(left: timesLeft)
        do {
            try Task.checkCancellation()
            let pubHistory = try await rooms.publicationHistory(of: shown.room)
            guard pubHistory.isEncrypted,
                  let group = readGroup(pubHistory, room: shown.room), !group.listingIncomplete,
                  let own = await rooms.ownUsername,
                  let ownRole = group.role(of: own), ownRole.manages else {
                notice = "Only admins and the owner can create docs."
                return nil
            }
            let groupMembers = try await rooms.freshMembers(of: group.room)
            let roster = groupMembers.map(group.member)
            let effectiveGrants = restricted ? (grants ?? GroupDocGrants()) : nil
            if let effectiveGrants {
                guard validateGrants(effectiveGrants, roster: roster, callerRole: ownRole, currentOccupants: [], currentDocMembers: [], includesAllAdmins: true) != nil else {
                    return nil
                }
            }

            // A database has one room for its editors' views, so a second phone making one stops here.
            func isMade(in group: Group) -> Bool {
                kind.isCompanion && group.docs.contains { $0.docKind == kind && $0.docID == preferredDocID }
            }
            guard !isMade(in: group) else { return nil }
            // An earlier try took a room for it and never heard back. That one is finished, and not a second one made.
            if isAnotherTry, let preferredDocID, let taken = group.docs.first(where: { $0.docID == preferredDocID }) {
                pendingIncompleteDocs[taken.room] = PendingIncompleteDoc(
                    room: taken.room, groupRoom: group.room, kind: kind, docID: preferredDocID,
                    restricted: restricted, grants: grants, payloads: initialPayloads, creator: own
                )
                return nil
            }

            // Collect valid bound pool rooms in order.
            var candidates = group.docPool
            var attempted = Set<String>()
            var claimedRoom: String?
            var claimedDocID: UUID?
            var latestGroup = group

            while let pool = candidates.first {
                try Task.checkCancellation()
                candidates.removeFirst()
                guard attempted.insert(pool.room).inserted else { continue }
                guard await docBinding(pool, in: latestGroup) == .bound else { continue }
                if let effectiveGrants {
                    let poolOccupants = try await rooms.channelOccupants(pool.room)
                    let poolMembers = try await rooms.freshMembers(of: pool.room)
                    guard validateGrants(
                        effectiveGrants, roster: roster, callerRole: ownRole,
                        currentOccupants: poolOccupants, currentDocMembers: poolMembers
                    ) != nil else {
                        return nil
                    }
                }
                try Task.checkCancellation()
                // Once we start posting the claim, cancellation must not leave the claimed room half-written.
                docUploadTasks[shown.room] = nil
                let docID = preferredDocID ?? UUID()
                let order = (latestGroup.docs.map(\.order).max() ?? -1) + 1
                let listing = GroupPost.doc(pool.room, docKind: kind, restricted: restricted, order: order, docID: docID)
                let left = timesLeft
                do {
                    try await rooms.post(listing.encoded(), to: group.room)
                } catch SharedRoomError.deliveryUnknown {
                    // Check fresh publication history to establish whether our claim landed first.
                }
                let replayHistory: SharedRoomHistory
                do { replayHistory = try await rooms.publicationHistory(of: group.room) } catch where left != timesLeft {
                    // The claim may be in. Without looking, the file would be added a second time.
                    await waitToBeInFront()
                    replayHistory = try await rooms.publicationHistory(of: group.room)
                }
                guard replayHistory.isEncrypted, let updated = readGroup(replayHistory, room: group.room) else {
                    throw SharedRoomError.deliveryUnknown
                }
                latestGroup = updated
                if updated.docs.first(where: { $0.room == pool.room })?.docID == docID {
                    claimedRoom = pool.room
                    claimedDocID = docID
                    break
                }
                guard !isMade(in: updated) else { return nil }
                // Lost the race on this pool room: try remaining unclaimed pool rooms.
                candidates = updated.docPool.filter { !attempted.contains($0.room) }
            }

            guard let room = claimedRoom, let docID = claimedDocID else {
                notice = "New docs are ready again once the owner's phone is online."
                return nil
            }

            let finished = await finishClaimedDoc(
                room: room,
                docID: docID,
                kind: kind,
                restricted: restricted,
                grants: grants,
                initialPayloads: initialPayloads,
                in: latestGroup,
                own: own,
                ownRole: ownRole,
                looked: looked,
                lostConnection: lostConnection
            )
            return finished ? room : nil
        } catch {
            if Self.isConnection(error), let lostConnection {
                lostConnection()
                return nil
            }
            notice = Self.describe(error)
            return nil
        }
    }

    private func finishClaimedDoc(
        room: String,
        docID: UUID,
        kind: GroupDocKind,
        restricted: Bool,
        grants: GroupDocGrants?,
        initialPayloads: (@MainActor (UUID) async throws -> [String])?,
        in group: Group,
        own: String,
        ownRole: GroupRole,
        looked: AccessLook,
        lostConnection: (() -> Void)?
    ) async -> Bool {
        let pending = PendingIncompleteDoc(
            room: room,
            groupRoom: group.room,
            kind: kind,
            docID: docID,
            restricted: restricted,
            grants: grants,
            payloads: initialPayloads,
            creator: own
        )
        // After a while away, who can open it is read again before anything is done with it.
        func checkIsCurrent() throws {
            guard looked.left == timesLeft || ContinuousClock.now - looked.at < accessLasts else {
                throw SharedRoomError.unavailable("This stopped when Totality was left. Try again.")
            }
        }
        do {
            let freshRoster = try await rooms.freshMembers(of: group.room).map(group.member)
            let beforeOccupants = try await rooms.channelOccupants(room)
            let beforeMembers = try await rooms.freshMembers(of: room)
            let effectiveGrants = restricted ? (grants ?? GroupDocGrants()) : nil
            let expected: [String: Int]
            if let effectiveGrants {
                guard let validated = validateGrants(
                    effectiveGrants, roster: freshRoster, callerRole: ownRole,
                    currentOccupants: beforeOccupants, currentDocMembers: beforeMembers
                ) else {
                    pendingIncompleteDocs[room] = pending
                    _ = await refresh(checking: nil)
                    return false
                }
                expected = validated
            } else {
                expected = expectedDocLevels(for: freshRoster, in: room, restricted: false, grants: nil, docDefault: group.docDefault)
            }
            try checkIsCurrent()
            if let failure = try await applyDocAudience(
                room: room, groupRoom: group.room, expected: expected,
                occupants: beforeOccupants, docMembers: beforeMembers, owner: group.owner, raises: ownRole == .owner,
                check: checkIsCurrent
            ) { throw failure }
            // Verify fresh occupants before forcing Megolm rotation and writing the first content.
            let afterOccupants = try await rooms.channelOccupants(room)
            let afterMembers = try await rooms.freshMembers(of: room)
            guard verifyDocAudience(occupants: afterOccupants, docMembers: afterMembers, expected: expected) else {
                pendingIncompleteDocs[room] = pending
                notice = "Couldn’t verify who is in this doc. Try again."
                _ = await refresh(checking: nil)
                return false
            }
            try await rooms.rotateSession(in: room)
            if let effectiveGrants {
                try checkIsCurrent()
                try await rooms.post(GroupDocGrantsPost(grants: effectiveGrants).encoded(), msgtype: SharedRoomMarker.groupDoc.messageType, to: room)
            }
            if let initialPayloads {
                for payload in try await initialPayloads(docID) {
                    try checkIsCurrent()
                    try await rooms.post(payload, msgtype: SharedRoomMarker.groupDoc.messageType, to: room)
                }
            }
            pendingIncompleteDocs[room] = nil
            _ = await refresh(checking: nil)
            return true
        } catch {
            pendingIncompleteDocs[room] = pending
            if Self.isConnection(error), let lostConnection { lostConnection() }
            else { notice = Self.describe(error) }
            _ = await refresh(checking: nil)
            return false
        }
    }

    /// Retries finishing a claimed doc room that failed after claim without claiming another pool room.
    @discardableResult
    public func retryIncompleteDoc(_ doc: GroupDoc, in shown: Group) async -> String? {
        await retryIncompleteDoc(doc, in: shown, lostConnection: nil)
    }

    private func retryIncompleteDoc(_ doc: GroupDoc, in shown: Group, lostConnection: (() -> Void)?) async -> String? {
        guard !isWorking, !closed, let pending = pendingIncompleteDocs[doc.room] else { return nil }
        isWorking = true
        defer { isWorking = false }
        let looked = AccessLook(left: timesLeft)
        do {
            // Someone may have closed it or changed who can open it since, and what it says now is what counts. The listing is
            // read last, so one restricted between the two has no access list here and isn't finished.
            let state = try await readDoc(doc, in: shown)
            let pubHistory = try await rooms.publicationHistory(of: shown.room)
            guard pubHistory.isEncrypted,
                  let group = readGroup(pubHistory, room: shown.room), !group.listingIncomplete,
                  let own = await rooms.ownUsername,
                  let ownRole = group.role(of: own), ownRole.manages,
                  pending.creator.lowercased() == own.lowercased(),
                  let liveDoc = group.docs.first(where: { $0.room == pending.room }), !liveDoc.pool else {
                notice = "Couldn’t finish this doc."
                return nil
            }
            let grants = state.grants ?? pending.grants
            guard liveDoc.docID == pending.docID, !state.isClosed, !liveDoc.restricted || grants != nil else {
                notice = "Couldn’t finish this doc."
                return nil
            }
            // All of it got there after all, and only the answer was lost.
            if state.isComplete {
                pendingIncompleteDocs[pending.room] = nil
                await loadDocs(in: shown)
                return pending.room
            }
            let finished = await finishClaimedDoc(
                room: pending.room,
                docID: pending.docID,
                kind: pending.kind,
                restricted: liveDoc.restricted,
                grants: liveDoc.restricted ? grants : nil,
                initialPayloads: pending.payloads,
                in: group,
                own: own,
                ownRole: ownRole,
                looked: looked,
                lostConnection: lostConnection
            )
            await loadDocs(in: shown)
            return finished ? pending.room : nil
        } catch {
            if Self.isConnection(error), let lostConnection { lostConnection() }
            else { notice = Self.describe(error) }
            return nil
        }
    }

    // MARK: - Restrict, Restore Inheritance, Set Doc Access, Doc Default

    /// Converts an inherited doc to restricted access. Kicks/downgrades excluded users and verifies fresh
    /// occupants BEFORE posting `restricted: true` in the group room, then re-verifies occupants and rotates Megolm.
    @discardableResult
    public func restrict(_ doc: GroupDoc, grants: GroupDocGrants, in shown: Group) async -> Bool {
        guard !isWorking, !closed, !waitsForCopy(shown) else { return false }
        accessReport = nil
        isWorking = true
        defer { isWorking = false }
        do {
            let pubHistory = try await rooms.publicationHistory(of: shown.room)
            guard pubHistory.isEncrypted,
                  let group = readGroup(pubHistory, room: shown.room), !group.listingIncomplete,
                  let own = await rooms.ownUsername,
                  let ownRole = group.role(of: own), ownRole.manages,
                  let liveDoc = group.docs.first(where: { $0.room == doc.room }), !liveDoc.pool,
                  rooms.membership(in: liveDoc.room) == .joined else {
                notice = "Can’t change access for this doc."
                return false
            }

            let docHistory = try await rooms.historyForAccessCheck(of: liveDoc.room)
            let state = GroupDocRoomState.reading(room: liveDoc.room, history: docHistory, in: group, doc: liveDoc)
            guard state.binding == .bound, !state.isVoided,
                  let docRole = docHistory.members.first(where: { $0.username.lowercased() == own.lowercased() }),
                  docRole.level >= GroupRole.owner.rawValue else {
                notice = state.isVoided ? GroupDocReplay.voidMessage : "Only the group’s owner can change access to this doc."
                return false
            }

            let roster = try await rooms.freshMembers(of: group.room).map(group.member)
            let beforeOccupants = try await rooms.channelOccupants(liveDoc.room)
            let beforeMembers = try await rooms.freshMembers(of: liveDoc.room)

            guard let expected = validateGrants(
                grants, roster: roster, callerRole: ownRole,
                currentOccupants: beforeOccupants, currentDocMembers: beforeMembers
            ) else {
                return false
            }

            let failure = try await applyDocAudience(
                room: liveDoc.room, groupRoom: group.room, expected: expected,
                occupants: beforeOccupants, docMembers: beforeMembers, owner: group.owner
            )

            // Fail closed BEFORE posting `restricted: true` if any excluded user/admin remains.
            let afterOccupants = try await rooms.channelOccupants(liveDoc.room)
            let afterMembers = try await rooms.freshMembers(of: liveDoc.room)
            accessReport = accessReport(room: liveDoc.room, grants: grants, expected: expected, owner: group.owner,
                                        before: (beforeOccupants, beforeMembers), after: (afterOccupants, afterMembers))
            guard verifyDocAudience(occupants: afterOccupants, docMembers: afterMembers, expected: expected) else {
                notice = "Couldn’t remove excluded members from this doc yet. Try again."
                return false
            }

            try await rooms.rotateSession(in: liveDoc.room)
            try await rooms.post(GroupDocGrantsPost(grants: grants).encoded(), msgtype: SharedRoomMarker.groupDoc.messageType, to: liveDoc.room)

            if let docKind = liveDoc.docKind {
                let listing = GroupPost.doc(liveDoc.room, docKind: docKind, restricted: true, order: liveDoc.order, docID: liveDoc.docID)
                try await rooms.post(listing.encoded(), to: group.room)
            }

            // Re-verify occupants after `restricted: true` lands to catch concurrent invites, and rotate Megolm.
            let finalOccupants = try await rooms.channelOccupants(liveDoc.room)
            let finalMembers = try await rooms.freshMembers(of: liveDoc.room)
            if !verifyDocAudience(occupants: finalOccupants, docMembers: finalMembers, expected: expected) {
                if let failure = try await applyDocAudience(
                    room: liveDoc.room, groupRoom: group.room, expected: expected,
                    occupants: finalOccupants, docMembers: finalMembers, owner: group.owner
                ) { throw failure }
                let recheckOccupants = try await rooms.channelOccupants(liveDoc.room)
                let recheckMembers = try await rooms.freshMembers(of: liveDoc.room)
                guard verifyDocAudience(occupants: recheckOccupants, docMembers: recheckMembers, expected: expected) else {
                    notice = "Someone joined while restricting this doc. Try again."
                    return false
                }
                try await rooms.rotateSession(in: liveDoc.room)
            }

            await load()
            if let failure {
                notice = Self.describe(failure)
                return false
            }
            return true
        } catch {
            notice = Self.describe(error)
            return false
        }
    }

    /// Updates per-role / per-person grants on an already-restricted doc. Enforces stricter invariant and
    /// admin-vs-admin owner-only rule before touching any membership or content.
    @discardableResult
    public func setDocAccess(_ doc: GroupDoc, grants: GroupDocGrants, in shown: Group) async -> Bool {
        guard !isWorking, !closed, !waitsForCopy(shown) else { return false }
        accessReport = nil
        isWorking = true
        defer { isWorking = false }
        do {
            let pubHistory = try await rooms.publicationHistory(of: shown.room)
            guard pubHistory.isEncrypted,
                  let group = readGroup(pubHistory, room: shown.room), !group.listingIncomplete,
                  let own = await rooms.ownUsername,
                  let ownRole = group.role(of: own), ownRole.manages,
                  let liveDoc = group.docs.first(where: { $0.room == doc.room }),
                  liveDoc.restricted, !liveDoc.pool,
                  rooms.membership(in: liveDoc.room) == .joined else {
                notice = "Only restricted docs support custom access."
                return false
            }

            let docHistory = try await rooms.historyForAccessCheck(of: liveDoc.room)
            let state = GroupDocRoomState.reading(room: liveDoc.room, history: docHistory, in: group, doc: liveDoc)
            guard state.binding == .bound, !state.isVoided,
                  let docRole = docHistory.members.first(where: { $0.username.lowercased() == own.lowercased() }),
                  docRole.level >= GroupRole.owner.rawValue else {
                notice = state.isVoided ? GroupDocReplay.voidMessage : "Only the group’s owner can change access to this doc."
                return false
            }

            let roster = try await rooms.freshMembers(of: group.room).map(group.member)
            let beforeOccupants = try await rooms.channelOccupants(liveDoc.room)
            let beforeMembers = try await rooms.freshMembers(of: liveDoc.room)

            guard let expected = validateGrants(
                grants, roster: roster, callerRole: ownRole,
                currentOccupants: beforeOccupants, currentDocMembers: beforeMembers
            ) else {
                return false
            }

            let failure = try await applyDocAudience(
                room: liveDoc.room, groupRoom: group.room, expected: expected,
                occupants: beforeOccupants, docMembers: beforeMembers, owner: group.owner
            )

            let afterOccupants = try await rooms.channelOccupants(liveDoc.room)
            let afterMembers = try await rooms.freshMembers(of: liveDoc.room)
            accessReport = accessReport(room: liveDoc.room, grants: grants, expected: expected, owner: group.owner,
                                        before: (beforeOccupants, beforeMembers), after: (afterOccupants, afterMembers))
            guard verifyDocAudience(occupants: afterOccupants, docMembers: afterMembers, expected: expected) else {
                notice = "Couldn’t confirm access changes for everyone. Try again."
                return false
            }

            let hadKick = !beforeOccupants.subtracting(afterOccupants).isEmpty
            if hadKick {
                try await rooms.rotateSession(in: liveDoc.room)
            }
            try await rooms.post(GroupDocGrantsPost(grants: grants).encoded(), msgtype: SharedRoomMarker.groupDoc.messageType, to: liveDoc.room)
            await load()
            if let failure {
                notice = Self.describe(failure)
                return false
            }
            return true
        } catch {
            notice = Self.describe(error)
            return false
        }
    }

    /// Restores group inheritance (`restricted -> false`): kicks all Guests (and ineligible users) FIRST and
    /// verifies them gone before updating levels, posting `restricted: false`, and posting a snapshot.
    @discardableResult
    public func restoreInheritance(
        _ doc: GroupDoc,
        snapshotPayloads: (@MainActor (SharedRoomHistory) throws -> [String])? = nil,
        in shown: Group
    ) async -> Bool {
        guard !isWorking, !closed, !waitsForCopy(shown) else { return false }
        isWorking = true
        defer { isWorking = false }
        do {
            let pubHistory = try await rooms.publicationHistory(of: shown.room)
            guard pubHistory.isEncrypted,
                  let group = readGroup(pubHistory, room: shown.room), !group.listingIncomplete,
                  let own = await rooms.ownUsername,
                  let ownRole = group.role(of: own), ownRole.manages,
                  let liveDoc = group.docs.first(where: { $0.room == doc.room }),
                  liveDoc.restricted, !liveDoc.pool,
                  rooms.membership(in: liveDoc.room) == .joined else {
                notice = "This doc already inherits group access."
                return false
            }

            let docHistory = try await rooms.historyForAccessCheck(of: liveDoc.room)
            let state = GroupDocRoomState.reading(room: liveDoc.room, history: docHistory, in: group, doc: liveDoc)
            guard state.binding == .bound, !state.isVoided,
                  let docRole = docHistory.members.first(where: { $0.username.lowercased() == own.lowercased() }),
                  docRole.level >= GroupRole.owner.rawValue else {
                notice = state.isVoided ? GroupDocReplay.voidMessage : "Only the group’s owner can change access to this doc."
                return false
            }

            let roster = try await rooms.freshMembers(of: group.room).map(group.member)
            let expected = expectedDocLevels(for: roster, in: liveDoc.room, restricted: false, grants: nil, docDefault: group.docDefault)
            let beforeOccupants = try await rooms.channelOccupants(liveDoc.room)

            // 1. Always kick Guests (and ineligible users) FIRST and verify gone before any listing or snapshot.
            let ineligible = beforeOccupants.filter { expected[$0.lowercased()] == nil }
            for handle in ineligible.sorted() {
                try? await rooms.remove(handle, from: liveDoc.room)
            }
            let afterKickOccupants = try await rooms.channelOccupants(liveDoc.room)
            guard afterKickOccupants.allSatisfy({ expected[$0.lowercased()] != nil }) else {
                notice = "Guests must be removed before restoring group access. Try again."
                return false
            }
            if !ineligible.isEmpty {
                try await rooms.rotateSession(in: liveDoc.room)
            }

            // 2. Update levels and invite missing eligible Members/Admins.
            let currentDocMembers = try await rooms.freshMembers(of: liveDoc.room)
            if let failure = try await applyDocAudience(
                room: liveDoc.room, groupRoom: group.room, expected: expected,
                occupants: afterKickOccupants, docMembers: currentDocMembers, owner: group.owner
            ) { throw failure }
            let afterUpdateOccupants = try await rooms.channelOccupants(liveDoc.room)
            let afterUpdateMembers = try await rooms.freshMembers(of: liveDoc.room)
            guard verifyDocAudience(occupants: afterUpdateOccupants, docMembers: afterUpdateMembers, expected: expected) else {
                notice = "Couldn’t update everyone’s access. Try again."
                return false
            }

            // 3. Post `restricted: false` listing, binding, and snapshot for newly added members.
            if let docKind = liveDoc.docKind {
                let listing = GroupPost.doc(liveDoc.room, docKind: docKind, restricted: false, order: liveDoc.order, docID: liveDoc.docID)
                try await rooms.post(listing.encoded(), to: group.room)
            }
            try await rooms.post(GroupPost.docBinding(to: group.room).encoded(), msgtype: SharedRoomMarker.group.messageType, to: liveDoc.room)
            let afterHistory = try await rooms.historyForAccessCheck(of: group.room)
            let updatedGroup = readGroup(afterHistory, room: group.room) ?? group
            var updatedDoc = updatedGroup.docs.first(where: { $0.room == liveDoc.room }) ?? liveDoc
            updatedDoc.restricted = false
            if let snapshotPayloads {
                for payload in try snapshotPayloads(state.sanitizedHistory) {
                    try await rooms.post(payload, msgtype: SharedRoomMarker.groupDoc.messageType, to: liveDoc.room)
                }
            } else {
                try await postDocSnapshotIfPossible(updatedDoc, in: updatedGroup)
            }
            await load()
            return true
        } catch {
            notice = Self.describe(error)
            return false
        }
    }

    /// Updates the group-wide Member default for inherited docs, skipping restricted docs after re-reading fresh history.
    @discardableResult
    public func setDocDefault(_ access: GroupDocAccess, in shown: Group) async -> Bool {
        await syncEditorViews(after: await changeDocDefault(access, in: shown), in: shown)
    }

    private func changeDocDefault(_ access: GroupDocAccess, in shown: Group) async -> Bool {
        guard !isWorking, !closed, !waitsForCopy(shown) else { return false }
        isWorking = true
        defer { isWorking = false }
        do {
            let pubHistory = try await rooms.publicationHistory(of: shown.room)
            guard pubHistory.isEncrypted,
                  let group = readGroup(pubHistory, room: shown.room), !group.listingIncomplete,
                  let own = await rooms.ownUsername,
                  group.role(of: own)?.manages == true else {
                notice = "Only admins and the owner can change doc defaults."
                return false
            }
            guard uncheckedInheritedOrPoolDocs(in: group, forLevel: GroupRole.member.rawValue).isEmpty else {
                notice = "Some docs haven't loaded on this phone yet. Try again."
                return false
            }
            let inherited = GroupDocAccessSnapshot.inheritedGrants(docDefault: access)
            for doc in docs(of: group) where !doc.restricted {
                guard await closeEditorViews(of: doc, exceptEditorsUnder: inherited, in: group) else {
                    notice = Self.editorViewsStillOpen
                    return false
                }
            }

            try await rooms.post(
                GroupPost.group(
                    name: group.name, template: group.template, showStatus: group.showStatus,
                    adminTags: group.adminTags, docDefault: access,
                    isPublic: group.isPublic ? true : nil,
                    summary: group.summary.isEmpty ? nil : group.summary
                ).encoded(),
                to: group.room
            )

            var missed = false
            for doc in docs(of: group) where !doc.restricted {
                // Re-read fresh group history before touching each doc and skip if restricted concurrently.
                let freshHistory = try await rooms.historyForAccessCheck(of: group.room)
                guard let latestGroup = readGroup(freshHistory, room: group.room), !latestGroup.listingIncomplete else {
                    missed = true
                    continue
                }
                guard let latestDoc = latestGroup.docs.first(where: { $0.room == doc.room }),
                      !latestDoc.pool, !latestDoc.restricted else { continue }

                do {
                    let groupMembers = try await rooms.freshMembers(of: group.room)
                    let regularMembers = groupMembers.filter {
                        // Custom roles have a doc level of their own.
                        $0.level >= GroupRole.member.rawValue && $0.level < GroupRole.manageLevel && latestGroup.member($0).customRole == nil
                    }
                    let docMembers = try await rooms.freshMembers(of: doc.room)
                    let present = Set(docMembers.map { $0.username.lowercased() })
                    if let targetLevel = access.powerLevel {
                        var touchedHandles: [String] = []
                        var invitedAny = false
                        for member in regularMembers {
                            let handle = member.username.lowercased()
                            if present.contains(handle) {
                                try await rooms.setLevel(targetLevel, for: member.username, in: doc.room)
                            } else {
                                try await rooms.invite(member.username, level: targetLevel, to: doc.room)
                                invitedAny = true
                            }
                            touchedHandles.append(handle)
                        }
                        if invitedAny {
                            try await rooms.post(GroupPost.docBinding(to: group.room).encoded(), msgtype: SharedRoomMarker.group.messageType, to: doc.room)
                        }
                        // Re-read fresh group membership and restricted state after invites/updates.
                        let afterMembers = try await rooms.freshMembers(of: group.room)
                        let afterRosterByHandle = Dictionary(
                            afterMembers.map {
                                ($0.username.lowercased(), group.member($0))
                            },
                            uniquingKeysWith: { first, _ in first }
                        )
                        for handle in touchedHandles {
                            guard let currentMember = afterRosterByHandle[handle], currentMember.role >= .member else {
                                if !(await removeAndRotate(handle, from: doc.room)) { missed = true }
                                continue
                            }
                        }
                        let afterHistory = try await rooms.historyForAccessCheck(of: group.room)
                        guard let afterGroup = readGroup(afterHistory, room: group.room), !afterGroup.listingIncomplete else {
                            missed = true
                            continue
                        }
                        if let afterDoc = afterGroup.docs.first(where: { $0.room == doc.room }), afterDoc.restricted {
                            let docHistory = try await rooms.historyForAccessCheck(of: doc.room)
                            let docState = GroupDocRoomState.reading(room: doc.room, history: docHistory, in: afterGroup, doc: afterDoc)
                            for handle in touchedHandles {
                                guard let currentMember = afterRosterByHandle[handle] else { continue }
                                if let grants = docState.grants, let cap = grants.expectedLevel(for: currentMember) {
                                    if targetLevel > cap {
                                        try await rooms.setLevel(cap, for: currentMember.username, in: doc.room)
                                    }
                                } else if !(await removeAndRotate(handle, from: doc.room)) {
                                    missed = true
                                }
                            }
                        }
                    } else {
                        var kickedAny = false
                        for member in regularMembers where present.contains(member.username.lowercased()) {
                            if await removeAndCheck(member.username.lowercased(), from: doc.room) {
                                kickedAny = true
                            } else {
                                missed = true
                            }
                        }
                        if kickedAny {
                            try await rooms.rotateSession(in: doc.room)
                        }
                    }
                } catch {
                    missed = true
                }
            }
            await load()
            if missed {
                notice = "Updated the default, though some docs couldn't be updated yet."
                return false
            }
            return true
        } catch {
            notice = Self.describe(error)
            return false
        }
    }

    // MARK: - Reading & Commenting

    /// Reads and validates a doc room using network-only `historyForAccessCheck(of:)`, failing closed offline.
    public func readDoc(_ doc: GroupDoc, in shown: Group) async throws -> GroupDocRoomState {
        try await readDoc(doc, in: shown, checked: nil)
    }

    /// `checked` is the group as the server just had it, when several docs are read at once.
    private func readDoc(_ doc: GroupDoc, in shown: Group, checked: Group?, again: Bool = true) async throws -> GroupDocRoomState {
        guard !closed else { throw SharedRoomError.notAllowed }
        let left = timesLeft
        do {
            let group = if let checked { checked } else {
                readGroup(try await rooms.historyForAccessCheck(of: shown.room), room: shown.room)
            }
            guard let group, !group.listingIncomplete,
                  let liveDoc = group.docs.first(where: { $0.room == doc.room }), !liveDoc.pool else {
                throw SharedRoomError.notAllowed
            }
            let isDoc = await rooms.isDocRoom(liveDoc.room)
            // Not knowing because Totality was left isn't a no.
            if isDoc == nil, left != timesLeft || !isInFront { throw SharedRoomError.stillOpening }
            guard isDoc == true else { throw SharedRoomError.notAllowed }
            let history = try await rooms.historyForAccessCheck(of: liveDoc.room)
            let state = GroupDocRoomState.reading(room: liveDoc.room, history: history, in: group, doc: liveDoc)
            guard state.binding == .bound else { throw SharedRoomError.notAllowed }
            if state.isVoided {
                throw SharedRoomError.failed(GroupDocReplay.voidMessage)
            }
            return await vouched(state)
        } catch SharedRoomError.notAllowed {
            evictDocFromListState(doc.room, in: shown.room)
            throw SharedRoomError.notAllowed
        } catch {
            if case .notAllowed = error as? SharedRoomError {
                evictDocFromListState(doc.room, in: shown.room)
            } else if again, left != timesLeft {
                // Totality was left during it, which says nothing about the doc.
                await waitToBeInFront()
                return try await readDoc(doc, in: shown, checked: nil, again: false)
            }
            throw error
        }
    }

    /// Posts a comment (`SharedRoomMarker.groupDocComment`) into a doc room after verifying `>= 25` live access.
    public func postDocComment(_ text: String, targetID: UUID? = nil, in doc: GroupDoc, group shown: Group) async throws {
        try await sendCommentBody(GroupDocCommentPost(targetID: targetID, text: text).encoded(), in: doc, group: shown)
    }

    /// This person's level in the doc's room, read now. Nil when they can't read it.
    public func freshDocLevel(_ doc: GroupDoc, group shown: Group) async -> Int? {
        guard let state = try? await readDoc(doc, in: shown), !state.isClosed, let own = await rooms.ownUsername else { return nil }
        return state.replay.sanitizedHistory.members.first { $0.username.lowercased() == own.lowercased() && !$0.isInvited }?.level
    }

    private func sendCommentBody(_ body: String, in doc: GroupDoc, group shown: Group) async throws {
        try checkNotCopying(shown)
        let state = try await readDoc(doc, in: shown)
        guard !state.isClosed, let own = await rooms.ownUsername else {
            evictDocFromListState(doc.room, in: shown.room)
            throw SharedRoomError.notAllowed
        }
        let member = state.replay.sanitizedHistory.members.first { $0.username.lowercased() == own.lowercased() && !$0.isInvited }
        guard let member else {
            evictDocFromListState(doc.room, in: shown.room)
            throw SharedRoomError.notAllowed
        }
        guard member.level >= 25 else {
            updateDocAccessLevelInListState(doc.room, to: member.level, in: shown.room)
            throw SharedRoomError.notAllowed
        }
        if let change = GroupCommentChange.decode(body) {
            var comments = state.replay.comments
            guard !state.replay.hasUncoveredGap, change.apply(to: &comments, sender: own, level: member.level) else {
                throw SharedRoomError.notAllowed
            }
        }
        do {
            try await rooms.post(body, msgtype: SharedRoomMarker.groupDocComment, to: doc.room)
        } catch SharedRoomError.notAllowed {
            evictDocFromListState(doc.room, in: shown.room)
            throw SharedRoomError.notAllowed
        } catch {
            if case .notAllowed = error as? SharedRoomError {
                evictDocFromListState(doc.room, in: shown.room)
            }
            throw error
        }
    }

    private func evictDocFromListState(_ docRoom: String, in groupRoom: String) {
        docRowChanges[docRoom, default: 0] += 1
        docChangesRead[docRoom] = nil
        docsArriving[groupRoom]?.removeAll { $0.doc.room == docRoom }
        if case .ready(var rows) = docsLoadState[groupRoom] {
            rows.removeAll { $0.doc.room == docRoom }
            docsLoadState[groupRoom] = rows.isEmpty ? .empty : .ready(rows)
        }
    }

    private func updateDocAccessLevelInListState(_ docRoom: String, to level: Int, in groupRoom: String) {
        if case .ready(let rows) = docsLoadState[groupRoom], rows.contains(where: { $0.doc.room == docRoom }) {
            docRowChanges[docRoom, default: 0] += 1
            docsLoadState[groupRoom] = .ready(rows.map { row in
                row.doc.room != docRoom ? row : GroupDocRowItem(
                    doc: row.doc,
                    preview: row.preview,
                    accessLevel: level,
                    problem: row.problem,
                    canRetryIncomplete: row.canRetryIncomplete,
                    file: row.file,
                    folderName: row.folderName,
                    place: row.place,
                    asked: row.asked
                )
            })
        }
    }

    // MARK: - Audience validation helpers

    private func validateGrants(
        _ grants: GroupDocGrants,
        roster: [GroupMember],
        callerRole: GroupRole,
        currentOccupants: Set<String>,
        currentDocMembers: [SharedRoomMember],
        includesAllAdmins: Bool = false
    ) -> [String: Int]? {
        let rosterByHandle = Dictionary(
            roster.map { ($0.username.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        // Stricter invariant: non-members can never hold access.
        for (handle, access) in grants.userGrants where access != .noAccess {
            guard rosterByHandle[handle.lowercased()] != nil else {
                notice = "Only current group members can be granted doc access."
                return nil
            }
        }
        let expected = expectedDocLevels(for: roster, in: "", restricted: true, grants: grants, docDefault: .edit)
        let occupantsLower = Set(currentOccupants.map { $0.lowercased() })
        // Admin-vs-admin owner-only rule: lowering or excluding an Admin is owner-only.
        let currentByHandle = Dictionary(
            currentDocMembers.map { ($0.username.lowercased(), $0.level) },
            uniquingKeysWith: { first, _ in first }
        )
        for member in roster where member.role == .admin {
            let handle = member.username.lowercased()
            let wasInRoom = includesAllAdmins || occupantsLower.contains(handle) || (currentByHandle[handle] ?? 0) >= GroupRole.manageLevel
            let newLevel = expected[handle]
            if wasInRoom, (newLevel ?? -1) < GroupRole.admin.rawValue, callerRole != .owner {
                notice = "Only the group's owner can restrict or remove another admin."
                return nil
            }
        }
        // Any unexpected non-member with >= 75 in room requires owner to kick.
        for handle in occupantsLower {
            if expected[handle] == nil, (currentByHandle[handle] ?? 0) >= GroupRole.manageLevel, callerRole != .owner {
                notice = "Only the group's owner can remove an admin."
                return nil
            }
        }
        return expected
    }

    func expectedDocLevels(
        for roster: [GroupMember],
        in room: String,
        restricted: Bool,
        grants: GroupDocGrants?,
        docDefault: GroupDocAccess
    ) -> [String: Int] {
        var expected: [String: Int] = [:]
        for member in roster {
            let handle = member.username.lowercased()
            if !restricted {
                switch member.role {
                case .owner: expected[handle] = GroupRole.owner.rawValue
                case .admin: expected[handle] = GroupRole.admin.rawValue
                case .member:
                    let access = member.customRole.map { $0.access(toDoc: room) } ?? docDefault
                    if let level = access.powerLevel { expected[handle] = level }
                case .guest:
                    break
                }
            } else if let grants {
                if let level = grants.expectedLevel(for: member) {
                    expected[handle] = level
                }
            } else if member.role == .owner {
                expected[handle] = GroupRole.owner.rawValue
            }
        }
        return expected
    }

    /// Applies each person's level on its own, so one that fails doesn't stop the others. Returns the last
    /// failure; the callers still check the room before they trust it. An admin can let people in but not raise
    /// them, so without `raises` they stay below what's expected until the owner's phone does it.
    private func applyDocAudience(
        room: String,
        groupRoom: String,
        expected: [String: Int],
        occupants: Set<String>,
        docMembers: [SharedRoomMember],
        owner: String?,
        raises: Bool = true,
        check: () throws -> Void = {}
    ) async throws -> Error? {
        var failure: Error?
        let currentLevels = Dictionary(
            docMembers.map { ($0.username.lowercased(), $0.level) },
            uniquingKeysWith: { first, _ in first }
        )
        let ownerHandle = owner?.lowercased()
        // 1. Kick excluded occupants first.
        for occupant in occupants.sorted() {
            let handle = occupant.lowercased()
            if handle == ownerHandle { continue }
            if expected[handle] == nil {
                try check()
                try? await rooms.remove(handle, from: room)
            }
        }
        // 2. Set levels for remaining occupants and invite missing ones.
        var invitedSomeone = false
        for (handle, targetLevel) in expected.sorted(by: { $0.key < $1.key }) {
            if handle == ownerHandle { continue }
            try check()
            if occupants.contains(where: { $0.lowercased() == handle }) {
                if let level = currentLevels[handle], !raises, level < targetLevel { continue }
                if currentLevels[handle] != targetLevel {
                    do { try await rooms.setLevel(targetLevel, for: handle, in: room) } catch { failure = error }
                }
            } else {
                do {
                    try await rooms.invite(handle, level: targetLevel, to: room)
                    invitedSomeone = true
                } catch { failure = error }
            }
        }
        if invitedSomeone {
            try await rooms.post(GroupPost.docBinding(to: groupRoom).encoded(), msgtype: SharedRoomMarker.group.messageType, to: room)
        }
        return failure
    }

    /// What each person's change came to, from who was in the doc before and who is in it now.
    private func accessReport(
        room: String, grants: GroupDocGrants, expected: [String: Int], owner: String?,
        before: (occupants: Set<String>, members: [SharedRoomMember]), after: (occupants: Set<String>, members: [SharedRoomMember])
    ) -> GroupDocAccessReport {
        func levels(_ state: (occupants: Set<String>, members: [SharedRoomMember])) -> [String: Int] {
            var levels = Dictionary(state.occupants.map { ($0.lowercased(), 0) }, uniquingKeysWith: { first, _ in first })
            for member in state.members { levels[member.username.lowercased()] = member.level }
            return levels
        }
        let old = levels(before), new = levels(after)
        let changes = Set(old.keys).union(expected.keys).sorted().compactMap { handle -> GroupDocAccessReport.Change? in
            guard handle != owner?.lowercased(), old[handle] != expected[handle] else { return nil }
            let target = expected[handle].map { $0 >= 50 ? GroupDocAccess.edit : $0 >= 25 ? .comment : .view } ?? .noAccess
            return .init(username: handle, access: target, saved: new[handle] == expected[handle])
        }
        return GroupDocAccessReport(room: room, grants: grants, changes: changes)
    }

    private func verifyDocAudience(
        occupants: Set<String>,
        docMembers: [SharedRoomMember],
        expected: [String: Int]
    ) -> Bool {
        let memberLevels = Dictionary(
            docMembers.map { ($0.username.lowercased(), $0.level) },
            uniquingKeysWith: { first, _ in first }
        )
        for occupant in occupants {
            let handle = occupant.lowercased()
            guard let maxLevel = expected[handle] else { return false }
            let actual = memberLevels[handle] ?? 0
            if actual > maxLevel {
                return false
            }
        }
        for member in docMembers {
            let handle = member.username.lowercased()
            guard let maxLevel = expected[handle], member.level <= maxLevel else {
                return false
            }
        }
        return true
    }

    // MARK: - Batch 12: Docs list, hosted creation, and encrypted uploads

    public static let poolEmptyMessage = "New docs are ready again once the owner’s phone is online."

    /// Whether the signed-in user may create or upload documents in `group` (owner and admins only).
    public func canCreateDocs(in group: Group) -> Bool {
        ownRole(in: group)?.manages == true
    }

    /// Whether at least one unclaimed, bound pool room is currently available for `group`.
    public func hasAvailablePoolRoom(in group: Group) -> Bool {
        #if DEBUG
        if debugDocs { return true }
        #endif
        return !poolDocs(of: group).isEmpty
    }

    /// A doc's rows in the list: one, or one for each file of a whole folder. None when it isn't shown there.
    private func docRows(
        _ doc: GroupDoc, read: Result<GroupDocRoomState, any Error>? = nil, own: String?, in liveGroup: Group
    ) async throws -> [GroupDocRowItem] {
        // Never listed, whatever state it's in.
        if doc.docKind?.isCompanion == true {
            await settleEditorViews(doc, in: liveGroup)
            return []
        }
        do {
            var state = if let read { try read.get() } else { try await readDoc(doc, in: liveGroup) }
            guard !state.isClosed else { return [] }
            state = await settleDocCopy(doc, state: state, own: own, in: liveGroup)
            let memberLevel: Int?
            if let own {
                memberLevel = state.replay.sanitizedHistory.members.first {
                    $0.username.lowercased() == own.lowercased() && !$0.isInvited
                }?.level
            } else {
                memberLevel = nil
            }
            guard let level = memberLevel, level >= 0 else { return [] }
            if state.replay.isComplete {
                pendingIncompleteDocs[doc.room] = nil
            }
            // A synced block's source isn't a document of its own; docs show it where it's used. Admins
            // still see sources here, so they can change who has access or close one.
            if let kind = doc.docKind, let host = docHosts[kind], host.syncedBlock(room: doc.room, replay: state.replay) != nil,
               !(own.flatMap { liveGroup.role(of: $0)?.manages } ?? false) {
                return []
            }
            let preview: GroupDocPreview
            if let kind = doc.docKind, let host = docHosts[kind] {
                preview = host.preview(room: doc.room, replay: state.replay)
            } else {
                let fallbackTitle = doc.docKind.map(GroupDocKind.fallbackTitle) ?? "Untitled"
                preview = GroupDocPreview(
                    docID: state.replay.docID ?? doc.docID,
                    title: fallbackTitle,
                    excerpt: nil,
                    itemCount: nil,
                    ref: nil,
                    isComplete: state.replay.isComplete,
                    isClosed: state.isClosed,
                    hasUnreadable: state.replay.hasUnreadable
                )
            }
            if let host = doc.docKind.flatMap({ docHosts[$0] }), state.replay.isComplete,
               let files = host.files(room: doc.room, replay: state.replay) {
                let rows = files.map { file in
                    let folder = GroupDocAttachment.shownFolder(file.attachment.folder)
                    return GroupDocRowItem(
                        doc: doc,
                        preview: GroupDocPreview(
                            docID: preview.docID, title: file.attachment.filename, excerpt: file.attachment.formattedSize,
                            isComplete: preview.isComplete, isClosed: preview.isClosed, hasUnreadable: preview.hasUnreadable,
                            folder: folder.isEmpty ? [preview.title] : folder
                        ),
                        accessLevel: level, file: file.id, folderName: preview.title, place: file.place
                    )
                }
                guard host.hasMoreThanFiles(room: doc.room, replay: state.replay) else { return rows }
                // Someone wrote in it with an older Totality. Their words get a row, or nobody would see them.
                return rows + [GroupDocRowItem(
                    doc: doc,
                    preview: GroupDocPreview(
                        docID: preview.docID, title: preview.title, excerpt: preview.excerpt, isComplete: preview.isComplete,
                        isClosed: preview.isClosed, hasUnreadable: preview.hasUnreadable, folder: rows.first.map { Array($0.preview.folder.prefix(1)) } ?? []
                    ),
                    // With its files gone it's a doc like any other, which can be removed itself.
                    accessLevel: level, folderName: rows.isEmpty ? nil : preview.title
                )]
            }
            let canRetryIncomplete = !preview.isComplete
                && pendingIncompleteDocs[doc.room]?.creator.lowercased() == own?.lowercased()
            return [GroupDocRowItem(
                doc: doc,
                preview: preview,
                accessLevel: level,
                canRetryIncomplete: canRetryIncomplete,
                asked: !state.replay.isComplete || state.replay.hasUncoveredGap ? own.flatMap { Self.askedForCopy(state.replay.sanitizedHistory, by: $0) } : nil
            )]
        } catch SharedRoomError.notAllowed {
            // Restricted doc this user cannot open, or removed: never appear in list.
            return []
        } catch SharedRoomError.unavailable(let reason) {
            throw SharedRoomError.unavailable(reason)
        } catch {
            if case .notAllowed = error as? SharedRoomError { return [] }
            if case .unavailable = error as? SharedRoomError { throw error }
            let fallbackTitle = doc.docKind.map(GroupDocKind.fallbackTitle) ?? "Untitled"
            let preview = GroupDocPreview(
                docID: doc.docID,
                title: fallbackTitle,
                isComplete: false,
                isClosed: false,
                hasUnreadable: true
            )
            return [GroupDocRowItem(
                doc: doc,
                preview: preview,
                accessLevel: 0,
                problem: Self.describe(error)
            )]
        }
    }

    /// Reads only the docs that others changed since their rows were read, or `added` here. The rest stay as they are.
    public func loadChangedDocs(added: String? = nil, in shown: Group) async {
        #if DEBUG
        if debugDocs { return }
        #endif
        guard !closed else { return }
        guard docsLoadState[shown.room]?.isRead == true, let live = group(shown.room) else { return await loadDocs(in: shown) }
        if case .ready(let rows) = docsLoadState[shown.room] {
            let listed = Set(docs(of: live).map(\.room)), left = rows.filter { listed.contains($0.doc.room) }
            if left.count < rows.count {
                for row in rows where !listed.contains(row.doc.room) { docChangesRead[row.doc.room] = nil }
                docsLoadState[shown.room] = left.isEmpty ? .empty : .ready(left)
            }
        }
        let own = await resolvedOwnUsername()
        for doc in docs(of: live) where doc.room == added || docChangesRead[doc.room] != docChanges[doc.room, default: 0] {
            // One that was stopped leaves this to whichever took its place.
            guard !Task.isCancelled else { return }
            // Read only once it's shown, so one that's interrupted is read again.
            let change = docChanges[doc.room, default: 0]
            // Counted before reading, so of two reads at once only the later one is shown.
            docRowChanges[doc.room, default: 0] += 1
            let mine = docRowChanges[doc.room]
            do {
                let read = try await docRows(doc, own: own, in: live)
                guard !closed, let state = docsLoadState[shown.room], state.isRead else { return }
                guard !Task.isCancelled else { return }
                guard docRowChanges[doc.room] == mine, docs(of: group(shown.room) ?? live).contains(where: { $0.room == doc.room }) else { continue }
                docChangesRead[doc.room] = change
                var rows: [GroupDocRowItem] = if case .ready(let rows) = state { rows } else { [] }
                rows.removeAll { $0.doc.room == doc.room }
                rows.insert(contentsOf: read, at: rows.firstIndex { ($0.doc.order, $0.doc.room) > (doc.order, doc.room) } ?? rows.endIndex)
                docsLoadState[shown.room] = rows.isEmpty ? .empty : .ready(rows)
            } catch {
                guard docRowChanges[doc.room] == mine, !Task.isCancelled else { return }
                docsLoadState[shown.room] = .error(Self.describe(error))
                return
            }
        }
    }

    /// Loads readable docs for `group`, hiding closed or restricted docs the signed-in user cannot open.
    /// Titles and excerpts are read strictly from each doc room's encrypted replay, never from group posts.
    public func loadDocs(in shown: Group) async {
        #if DEBUG
        if debugDocs { return }
        #endif
        guard !closed else { return }
        let hadRows = docsLoadState[shown.room], left = timesLeft
        let number = (docLoads[shown.room]?.started ?? 0) + 1
        docLoads[shown.room, default: (0, 0)].started = number
        if hadRows == nil {
            docsLoadState[shown.room] = .loading
        }
        do {
            if self.group(shown.room) == nil {
                _ = await refresh(checking: nil)
            }
            guard !isSaved(shown) else { throw SharedRoomError.unavailable(rooms.unavailableReason ?? "Couldn’t load docs.") }
            let liveGroup = self.group(shown.room) ?? shown
            let own = (await resolvedOwnUsername())
            let ordered = docs(of: liveGroup).sorted { a, b in
                if a.order != b.order { return a.order < b.order }
                return a.room < b.room
            }
            defer { docsArriving[shown.room] = nil }
            // Everyone's access to every doc is judged by one fresh look at the group. Opening a doc looks again.
            let history = ordered.isEmpty ? nil : try? await rooms.historyForAccessCheck(of: shown.room)
            let checked = history.flatMap { readGroup($0, room: shown.room) }
            var items: [GroupDocRowItem] = [], rest = ordered[...], changes: [String: Int?] = [:], read: [String: Int] = [:]
            func listed() -> Set<String> { Set(docs(of: self.group(shown.room) ?? liveGroup).map(\.room)) }
            // Rows changed, added or taken away by themselves since these were read are the newer ones.
            func isCurrent(_ room: String) -> Bool { changes[room].map { $0 == docRowChanges[room] } ?? false }
            while !rest.isEmpty {
                let some = Array(rest.prefix(8))
                rest = rest.dropFirst(8)
                for doc in some {
                    changes[doc.room] = .some(docRowChanges[doc.room])
                    read[doc.room] = docChanges[doc.room, default: 0]
                }
                // Several at once, since each takes the server a moment.
                let reads = some.map { doc -> Task<Result<GroupDocRoomState, any Error>, Never>? in
                    guard doc.docKind?.isCompanion != true else { return nil }
                    return Task {
                        do { return .success(try await readDoc(doc, in: liveGroup, checked: checked)) } catch { return .failure(error) }
                    }
                }
                for (index, doc) in some.enumerated() {
                    items += try await docRows(doc, read: await reads[index]?.value, own: own, in: liveGroup)
                }
                if hadRows == nil, !rest.isEmpty { docsArriving[shown.room] = items.filter { listed().contains($0.doc.room) && isCurrent($0.doc.room) } }
            }
            guard !closed, number > (docLoads[shown.room]?.shown ?? 0) else { return }
            docLoads[shown.room]?.shown = number
            let here = listed()
            items.removeAll { !isCurrent($0.doc.room) }
            if case .ready(let now) = docsLoadState[shown.room] { items += now.filter { !isCurrent($0.doc.room) } }
            // A folder's files keep the order the doc has them in.
            items = items.enumerated().filter { here.contains($0.element.doc.room) }
                .sorted { ($0.element.doc.order, $0.element.doc.room, $0.offset) < ($1.element.doc.order, $1.element.doc.room, $1.offset) }
                .map(\.element)
            docsLoadState[shown.room] = items.isEmpty ? .empty : .ready(items)
            await restoreFolder(in: liveGroup)
            for (room, change) in read where isCurrent(room) { docChangesRead[room] = here.contains(room) ? change : nil }
            // Whatever came or changed in the meantime.
            if here.contains(where: { docChangesRead[$0] != docChanges[$0, default: 0] }) { await loadChangedDocs(in: shown) }
        } catch {
            guard number > (docLoads[shown.room]?.shown ?? 0) else { return }
            // Totality was left during it. What's shown stays, and is read again once it's back.
            if !isInFront || left != timesLeft, hadRows?.isRead == true {
                docsToReadAgain.insert(shown.room)
                if isInFront { readDocsAgain() }
                return
            }
            docsLoadState[shown.room] = .error(Self.describe(error))
        }
    }

    /// Creates a new Reader doc or Tasks list via `GroupDocHosting`, keeping titles inside the doc room only.
    @discardableResult
    public func createHostedDoc(
        kind: GroupDocKind,
        title: String,
        from ref: ContentRef? = nil,
        restricted: Bool = false,
        grants: GroupDocGrants? = nil,
        in shown: Group
    ) async -> String? {
        guard canCreateDocs(in: shown) else {
            notice = "Only admins and the owner can create docs."
            return nil
        }
        guard let host = docHosts[kind] else {
            notice = "This document type isn’t ready right now."
            return nil
        }
        guard hasAvailablePoolRoom(in: shown) else {
            notice = Self.poolEmptyMessage
            return nil
        }
        do {
            let initial = try await host.initialPayloads(title: title, from: ref)
            let created = await createDocImpl(
                kind: kind,
                docID: initial.docID,
                restricted: restricted,
                grants: grants,
                initialPayloads: { _ in initial.payloads },
                in: shown
            )
            if created != nil {
                await loadDocs(in: shown)
                scheduleOwnedDocPoolTopUps()
            } else if pendingIncompleteDocs.values.contains(where: { $0.groupRoom == shown.room && $0.docID == initial.docID }) {
                await loadDocs(in: shown)
            }
            return created
        } catch {
            notice = Self.describe(error)
            return nil
        }
    }

    /// A new Reader doc with these words, sealed into its own room.
    /// Whether there are marks of the person's own to ask about before these words become a group doc.
    func asksAboutMarks(_ writing: GroupDocText) async -> Bool {
        guard let source = writing.source, let host = docHosts[.reader] else { return false }
        return await host.hasMarks(on: source)
    }

    public func createDoc(title: String, text: String, in shown: Group) async -> String? {
        await createDoc(GroupDocText(title: title, text: text), in: shown)
    }

    /// A live group doc from someone's own writing, photos included. Their own copy isn't touched. An impatient
    /// second tap makes nothing, and no room is taken until every photo is up.
    public func createDoc(_ writing: GroupDocText, in shown: Group) async -> String? {
        guard !closed, !isAddingWriting else { return nil }
        isAddingWriting = true
        defer { isAddingWriting = false }
        guard canCreateDocs(in: shown), let host = docHosts[.reader], hasAvailablePoolRoom(in: shown) else {
            notice = hasAvailablePoolRoom(in: shown) ? "Only admins and the owner can create docs." : Self.poolEmptyMessage
            return nil
        }
        do {
            let initial = try await host.initialPayloads(writing: writing) { try await self.sendSealed($0) }
            try Task.checkCancellation()
            let created = await createDocImpl(
                kind: .reader, docID: initial.docID, restricted: false, grants: nil,
                initialPayloads: { _ in initial.payloads }, in: shown
            )
            if created != nil {
                await loadDocs(in: shown)
                scheduleOwnedDocPoolTopUps()
            } else if pendingIncompleteDocs.values.contains(where: { $0.groupRoom == shown.room && $0.docID == initial.docID }) {
                await loadDocs(in: shown)
            }
            return created
        } catch {
            notice = Self.describe(error)
            return nil
        }
    }

    /// Sends bytes that are already sealed, the way a doc's files go.
    private func sendSealed(_ bytes: Data) async throws -> String {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try bytes.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        return try await sendPiece(file) { _ in }
    }

    /// Opens live validated doc state and resolves the signed-in user's live access level in the doc room.
    public func openDocState(_ doc: GroupDoc, in shown: Group) async throws -> (state: GroupDocRoomState, accessLevel: Int) {
        let state = try await readDoc(doc, in: shown)
        guard !state.isClosed else {
            evictDocFromListState(doc.room, in: shown.room)
            throw SharedRoomError.notAllowed
        }
        guard let own = (await resolvedOwnUsername()),
              let member = state.replay.sanitizedHistory.members.first(where: {
                  $0.username.lowercased() == own.lowercased() && !$0.isInvited
              }),
              member.level >= 0
        else {
            evictDocFromListState(doc.room, in: shown.room)
            throw SharedRoomError.notAllowed
        }
        return (state, member.level)
    }

    /// Posts an edit/snapshot mutation (`SharedRoomMarker.groupDoc`) after verifying `>= 50` live edit access.
    public func postDocMutation(_ body: String, in doc: GroupDoc, group shown: Group) async throws {
        try await postDocMutation(body, in: doc, group: shown, atLeast: 0)
    }

    /// `atLeast` asks for more than editing takes, checked right before it's sent.
    func postDocMutation(_ body: String, in doc: GroupDoc, group shown: Group, atLeast level: Int) async throws {
        try checkNotCopying(shown)
        let state = try await readDoc(doc, in: shown)
        guard !state.isClosed, let own = (await resolvedOwnUsername()) else {
            evictDocFromListState(doc.room, in: shown.room)
            throw SharedRoomError.notAllowed
        }
        let member = state.replay.sanitizedHistory.members.first {
            $0.username.lowercased() == own.lowercased() && !$0.isInvited
        }
        guard let member else {
            evictDocFromListState(doc.room, in: shown.room)
            throw SharedRoomError.notAllowed
        }
        // A form response needs only comment access; every other change needs edit access. The replay checks
        // the same on every device.
        let needed = max(level, Self.isFormResponse(body) ? 25 : 50)
        guard member.level >= needed else {
            updateDocAccessLevelInListState(doc.room, to: member.level, in: shown.room)
            throw SharedRoomError.notAllowed
        }
        do {
            try await rooms.post(body, msgtype: SharedRoomMarker.groupDoc.messageType, to: doc.room)
            // Folder review and upload both use this list to skip paths already present.
            if body == Self.closeBody, member.level >= GroupRole.admin.rawValue {
                evictDocFromListState(doc.room, in: shown.room)
            }
        } catch SharedRoomError.notAllowed {
            evictDocFromListState(doc.room, in: shown.room)
            throw SharedRoomError.notAllowed
        } catch {
            if case .notAllowed = error as? SharedRoomError {
                evictDocFromListState(doc.room, in: shown.room)
            }
            throw error
        }
    }

    static func isFormResponse(_ body: String) -> Bool {
        struct Kind: Decodable { let kind: String? }
        return (try? JSONDecoder().decode(Kind.self, from: Data(body.utf8)))?.kind == "dbResponse"
    }

    /// Posts a comment (`SharedRoomMarker.groupDocComment`) from a host view, supporting either encoded
    /// `GroupDocCommentPost` JSON or plain comment text.
    public func postDocCommentPayload(_ payload: String, in doc: GroupDoc, group shown: Group) async throws {
        if GroupCommentChange.decode(payload) != nil || GroupDocMarkKind.isMark(payload) {
            try await sendCommentBody(payload, in: doc, group: shown)
        } else if let decoded = GroupDocCommentPost.decode(payload) {
            try await postDocComment(decoded.text, targetID: decoded.targetID ?? decoded.taskID, in: doc, group: shown)
        } else {
            try await postDocComment(payload, targetID: nil, in: doc, group: shown)
        }
    }

    /// Downloads encrypted ciphertext for an attachment referenced inside a group doc.
    public func downloadAttachment(from location: String) async throws -> Data {
        try await rooms.downloadEncryptedBlob(from: location)
    }

    /// One piece of a sealed file. A connection that drops, as it does when Totality is left, costs that piece
    /// alone and not the ones before it.
    func sendPiece(_ piece: URL, upload: UUID? = nil, progress: @escaping @Sendable (Double) -> Void) async throws -> String {
        var tries = 0
        defer { if let upload { waitingFiles.remove(upload) } }
        while true {
            try Task.checkCancellation()
            guard !closed else { throw CancellationError() }
            do {
                return try await rooms.uploadEncryptedBlob(piece, progress: progress)
            } catch where Self.isConnection(error) && (upload != nil || tries < 3) {
                try Task.checkCancellation()
                if let upload { waitingFiles.insert(upload) }
                await waitToBeInFront()
                try await Task.sleep(for: folderPause * (upload == nil ? 1 : 1 << min(tries, 4)))
                tries += 1
            }
        }
    }

    /// Starts an asynchronous file upload so the UI can show progress and cancel immediately.
    public func startFileUpload(_ sourceURL: URL, caption: String? = nil, in shown: Group) {
        guard !isAddingFolder(to: shown) else { return }
        // Try again is for the newest one, whatever came from the Reader before it.
        readerUploads[shown.room] = nil
        docUploadTasks[shown.room]?.cancel()
        docUploadTasks[shown.room] = Task { @MainActor [weak self] in
            guard let self else { return nil }
            return await self.uploadFile(sourceURL, caption: caption, in: shown)
        }
    }

    /// Adds something from the Reader: a plain copy is made for the upload to seal, then removed.
    public func startReaderUpload(_ item: ReaderAttachment, source: any ReaderAttachmentSource, in shown: Group) {
        guard !isAddingFolder(to: shown) else { return }
        docUploadTasks[shown.room]?.cancel()
        let id = UUID()
        readerAdds[shown.room] = ReaderAdd(id: id, item: item.id, isDone: false)
        docUploadTasks[shown.room] = Task { @MainActor [weak self] in
            let room = await self?.uploadFromReader(item, source: source, attempt: id, in: shown)
            guard let self, readerAdds[shown.room]?.id == id else { return room }
            // A failed one stays, with its card and Try again. Anything else that didn't finish is put away.
            if room != nil { readerAdds[shown.room]?.isDone = true } else if docUploadState[shown.room] == nil { readerAdds[shown.room] = nil }
            return room
        }
    }

    /// The same, waiting for it. The new doc's room, or nil when it didn't get there.
    public func addFromReader(_ item: ReaderAttachment, source: any ReaderAttachmentSource, in shown: Group) async -> String? {
        guard !isAddingFolder(to: shown) else { return nil }
        startReaderUpload(item, source: source, in: shown)
        return await docUploadTasks[shown.room]?.value
    }

    private func readerCopy(_ item: ReaderAttachment, from source: any ReaderAttachmentSource, upload: UUID) async throws -> URL {
        var waits = 0
        defer { waitingFiles.remove(upload) }
        while !closed {
            try Task.checkCancellation()
            do {
                return try await source.copy(item)
            } catch {
                guard waits < Self.mostCopyWaits,
                      Self.isConnection(error) || (error as? CocoaError)?.code == .ubiquitousFileUnavailable else { throw error }
                waitingFiles.insert(upload)
                try await Task.sleep(for: folderPause * (1 << min(waits, 4)))
                waits += 1
                await waitToBeInFront()
            }
        }
        throw CancellationError()
    }

    private func uploadFromReader(_ item: ReaderAttachment, source: any ReaderAttachmentSource, attempt: UUID, in shown: Group) async -> String? {
        guard !closed else { return nil }
        let preparing = UUID()
        docUploadState[shown.room] = .uploading(id: preparing, filename: item.filename, progress: 0)
        let copy: URL
        do {
            copy = try await readerCopy(item, from: source, upload: preparing)
        } catch {
            if case .uploading(preparing, _, _) = docUploadState[shown.room] { docUploadState[shown.room] = nil }
            guard !closed, !Task.isCancelled, readerAdds[shown.room]?.id == attempt else { return nil }
            notice = "\(item.filename) couldn’t be read from the Reader. Try again."
            return nil
        }
        guard !Task.isCancelled, !closed, readerAdds[shown.room]?.id == attempt else {
            ReaderCopies.remove(copy)
            if case .uploading(preparing, _, _) = docUploadState[shown.room] { docUploadState[shown.room] = nil }
            return nil
        }
        // Keep one progress job through copying, sealing, sending and claiming.
        defer {
            ReaderCopies.remove(copy)
            if case .uploading(preparing, _, _) = docUploadState[shown.room] { docUploadState[shown.room] = nil }
        }
        // Read now: the upload removes the plain copy once it's sealed.
        let stamp = try? await source.stamps(of: [item])[item.id]
        let hash = item.revision == nil ? await Self.contentHash(of: copy) : nil
        guard !closed, !Task.isCancelled, readerAdds[shown.room]?.id == attempt else { return nil }
        readerUploads[shown.room] = (item, source)
        let room = await uploadFile(copy, caption: nil, folder: [], uploadID: preparing, in: shown)
        if let room, let stamp { await recordOrigin(item, mark: .init(stamp: stamp, hash: hash), room: room, in: shown) }
        // A newer one that replaced this keeps its own.
        if readerAdds[shown.room]?.id == attempt {
            if case .failed = docUploadState[shown.room] {} else { readerUploads[shown.room] = nil }
        }
        return room
    }

    /// Encrypts `sourceURL` on-device with a fresh per-file key, uploads only ciphertext, then claims a pool room
    /// and creates the Reader doc referencing it. Cancellation claims no pool room; failure keeps the local original.
    @discardableResult
    public func uploadFile(_ sourceURL: URL, caption: String? = nil, folder: [String] = [], in shown: Group) async -> String? {
        await uploadFile(sourceURL, caption: caption, folder: folder, uploadID: UUID(), in: shown)
    }

    private func uploadFile(_ sourceURL: URL, caption: String?, folder: [String], uploadID: UUID, in shown: Group) async -> String? {
        guard !closed, !Task.isCancelled else { return nil }
        guard canCreateDocs(in: shown) else {
            notice = "Only admins and the owner can upload files."
            return nil
        }
        guard !isWorking else {
            notice = "Another change is in progress. Try again."
            return nil
        }
        guard hasAvailablePoolRoom(in: shown) else {
            notice = Self.poolEmptyMessage
            return nil
        }
        let left = timesLeft
        let rawName = sourceURL.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        let filename = rawName.isEmpty ? "File" : rawName
        docUploadState[shown.room] = .uploading(id: uploadID, filename: filename, progress: 0)

        let scoped = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if scoped { sourceURL.stopAccessingSecurityScopedResource() }
        }

        do {
            try Task.checkCancellation()
            guard let host = docHosts[.reader] else {
                throw SharedRoomError.failed("Reader isn’t ready right now.")
            }

            let draft = try await Task.detached(priority: .userInitiated) {
                try GroupDocAttachmentCrypto.sealFile(
                    sourceURL,
                    filename: filename,
                    caption: caption
                ) { fraction in
                    Task { @MainActor [weak self] in
                        self?.updateUploadProgress(id: uploadID, in: shown.room, progress: fraction * 0.35)
                    }
                }
            }.value
            defer { draft.cleanup() }
            // Sealed now, so a plain copy made for this has done its job. Nothing else is touched.
            ReaderCopies.remove(sourceURL)

            try Task.checkCancellation()

            let locations = try await GroupDocAttachmentCrypto.send(draft.sealedFile) { fraction in
                Task { @MainActor [weak self] in
                    self?.updateUploadProgress(id: uploadID, in: shown.room, progress: 0.35 + fraction * 0.65)
                }
            } piece: { try await self.sendPiece($0, upload: uploadID, progress: $1) }

            try Task.checkCancellation()

            let attachment = draft.attachment(locations: locations, folder: folder)
            let initial = try await host.initialPayloads(for: attachment)

            try Task.checkCancellation()

            // Claim pool room ONLY after encryption and ciphertext upload have both completed.
            guard let room = await makeFileDoc(initial.docID, payloads: initial.payloads, left: left, upload: uploadID, in: shown) else {
                try Task.checkCancellation()
                guard !closed else { return nil }
                docUploadTasks[shown.room] = nil
                if pendingIncompleteDocs.values.contains(where: { $0.groupRoom == shown.room && $0.docID == initial.docID }) {
                    if case .uploading(let currentID, _, _) = docUploadState[shown.room], currentID == uploadID {
                        docUploadState[shown.room] = nil
                    }
                    await loadDocs(in: shown)
                    return nil
                }
                let message = notice ?? Self.poolEmptyMessage
                docUploadState[shown.room] = .failed(
                    id: uploadID,
                    filename: filename,
                    caption: caption,
                    sourceURL: sourceURL,
                    error: message
                )
                return nil
            }
            if case .uploading(let currentID, _, _) = docUploadState[shown.room], currentID == uploadID {
                finishFileReport(shown.room, doc: room)
                docUploadState[shown.room] = nil
            }
            docUploadTasks[shown.room] = nil
            if folder.isEmpty { await loadDocs(in: shown) } else { await loadChangedDocs(added: room, in: shown) }
            scheduleOwnedDocPoolTopUps()
            return room
        } catch is CancellationError {
            if case .uploading(let currentID, _, _) = docUploadState[shown.room], currentID == uploadID {
                docUploadState[shown.room] = nil
                docUploadTasks[shown.room] = nil
            }
            return nil
        } catch {
            if Task.isCancelled {
                if case .uploading(let currentID, _, _) = docUploadState[shown.room], currentID == uploadID {
                    docUploadState[shown.room] = nil
                    docUploadTasks[shown.room] = nil
                }
                return nil
            }
            docUploadTasks[shown.room] = nil
            docUploadState[shown.room] = .failed(
                id: uploadID,
                filename: filename,
                caption: caption,
                sourceURL: sourceURL,
                error: Self.describe(error)
            )
            return nil
        }
    }

    /// Gives what's on the server by now a doc. Being left before it has one costs another look at the group and no upload.
    func makeFileDoc(_ docID: UUID, payloads: [String], left: Int, isAnotherTry: Bool = false, upload: UUID? = nil, in shown: Group) async -> String? {
        let said = notice
        var room: String?
        var attempt = 0
        defer { if let upload { waitingFiles.remove(upload) } }
        while !closed && !Task.isCancelled {
            var offline = false
            let onLoss: (() -> Void)? = upload == nil ? nil : { offline = true }
            room = await createDocImpl(
                kind: .reader,
                docID: docID,
                restricted: false,
                grants: nil,
                initialPayloads: { _ in payloads },
                isAnotherTry: isAnotherTry || attempt > 0,
                lostConnection: onLoss,
                in: group(shown.room) ?? shown
            )
            if room == nil, !offline {
                room = await finishPartway(docID, in: shown, lostConnection: onLoss)
            }
            if room != nil { putBack(said) }
            guard room == nil, !closed, offline || !isClaimed(docID, in: shown) else { break }
            // Keep the sealed locations and the same doc ID. Replay checks for a claim
            // whose reply was lost before another pool room can be taken.
            if offline, let upload {
                waitingFiles.insert(upload)
                try? await Task.sleep(for: folderPause * (1 << min(attempt, 4)))
            } else if attempt > 0 || left == timesLeft {
                break
            }
            attempt += 1
            await waitToBeInFront()
            putBack(said)
        }
        return room
    }

    /// Being left or losing the connection can stop a file once it has its row. It's all on the server by then, so the
    /// rest is a few short steps. Nil leaves the row with its Try again.
    private func finishPartway(_ docID: UUID, in shown: Group, lostConnection: (() -> Void)? = nil) async -> String? {
        for attempt in 0..<3 {
            guard isClaimed(docID, in: shown) else { return nil }
            await waitToBeInFront()
            // The group couldn't be read either, so its row isn't known yet.
            if group(shown.room)?.docs.contains(where: { $0.docID == docID }) != true { _ = await refresh(checking: nil) }
            guard !closed, let live = group(shown.room), let doc = live.docs.first(where: { $0.docID == docID }) else { continue }
            if pendingIncompleteDocs[doc.room] == nil {
                // Read as whole in the meantime, or closed.
                return (try? await readDoc(doc, in: live)).flatMap { $0.isComplete && !$0.isClosed ? doc.room : nil }
            }
            var offline = false
            let onLoss: (() -> Void)? = lostConnection == nil ? nil : { offline = true }
            if let room = await retryIncompleteDoc(doc, in: live, lostConnection: onLoss) { return room }
            if offline {
                lostConnection?()
                return nil
            }
            if attempt < 2 { try? await Task.sleep(for: folderPause * (1 << attempt)) }
        }
        return nil
    }

    func isClaimed(_ docID: UUID, in shown: Group) -> Bool {
        pendingIncompleteDocs.values.contains { $0.groupRoom == shown.room && $0.docID == docID }
            || group(shown.room)?.docs.contains { $0.docID == docID } == true
    }

    /// Aborts any in-flight upload in `shown` before claiming a pool room.
    public func cancelUpload(in shown: Group) {
        guard let task = docUploadTasks[shown.room] else { return }
        task.cancel()
        docUploadTasks[shown.room] = nil
        if case .uploading = docUploadState[shown.room] {
            docUploadState[shown.room] = nil
        }
    }

    /// Restarts a failed upload asynchronously so the UI can track progress and cancel if needed.
    public func startRetryUpload(in shown: Group) {
        guard case .failed(_, _, let caption, let sourceURL, _) = docUploadState[shown.room] else {
            return
        }
        if let (item, source) = readerUploads[shown.room] { return startReaderUpload(item, source: source, in: shown) }
        startFileUpload(sourceURL, caption: caption, in: shown)
    }

    /// Restarts a failed upload from the local original file.
    @discardableResult
    public func retryUpload(in shown: Group) async -> String? {
        guard case .failed(_, _, let caption, let sourceURL, _) = docUploadState[shown.room] else {
            return nil
        }
        return await uploadFile(sourceURL, caption: caption, in: shown)
    }

    /// Clears a failed upload notice without touching the local original file.
    public func dismissUploadFailure(in shown: Group) {
        if case .failed = docUploadState[shown.room] {
            readerUploads[shown.room] = nil
            readerAdds[shown.room] = nil
            docUploadState[shown.room] = nil
        }
    }

    private func updateUploadProgress(id: UUID, in groupRoom: String, progress: Double) {
        guard case .uploading(let currentID, let filename, let previous) = docUploadState[groupRoom],
              currentID == id else { return }
        let clamped = progress.isFinite ? min(max(progress, 0), 1) : 0
        docUploadState[groupRoom] = .uploading(id: currentID, filename: filename, progress: max(previous, clamped))
    }
}

/// One readable doc row in a group's Docs tab, built solely from doc-room replay.
public struct GroupDocRowItem: Identifiable, Equatable, Sendable {
    public let doc: GroupDoc
    public let preview: GroupDocPreview
    public let accessLevel: Int
    public let problem: String?
    public let canRetryIncomplete: Bool
    /// Which file of the doc this is, and what the doc is called, when the doc is a whole folder.
    public let file: UUID?
    public let folderName: String?
    /// Where the file goes among the doc's others.
    public let place: Double
    /// When this phone asked for a copy it can't read yet.
    public let asked: Date?

    public init(
        doc: GroupDoc,
        preview: GroupDocPreview,
        accessLevel: Int,
        problem: String? = nil,
        canRetryIncomplete: Bool = false,
        file: UUID? = nil,
        folderName: String? = nil,
        place: Double = 0,
        asked: Date? = nil
    ) {
        self.asked = asked
        self.file = file
        self.place = place
        self.folderName = folderName
        self.doc = doc
        self.preview = preview
        self.accessLevel = accessLevel
        self.problem = problem
        self.canRetryIncomplete = canRetryIncomplete
    }

    public var id: String { file.map { "\(doc.room)/\($0.uuidString)" } ?? doc.room }
    public var kind: GroupDocKind { doc.docKind ?? .reader }
    public var title: String { preview.title }
    /// What the doc it's in is called.
    public var docTitle: String { folderName ?? title }
    public var restricted: Bool { doc.restricted }
}

/// When who can open a doc began to be read, and how often Totality had been left by then.
struct AccessLook {
    let left: Int
    let at = ContinuousClock.now
}

struct PendingIncompleteDoc {
    let room: String
    let groupRoom: String
    let kind: GroupDocKind
    let docID: UUID
    let restricted: Bool
    let grants: GroupDocGrants?
    let payloads: (@MainActor (UUID) async throws -> [String])?
    let creator: String
}

/// Loading state for the Docs tab of one group.
public enum GroupDocsListState: Equatable, Sendable {
    /// Whether the whole list has been read, even if there's nothing in it.
    var isRead: Bool {
        switch self {
        case .ready, .empty: true
        case .loading, .error: false
        }
    }

    case loading
    case empty
    case ready([GroupDocRowItem])
    case error(String)
}

/// Progress or failure state for an encrypted group doc upload.
public enum GroupDocUploadState: Equatable, Sendable {
    case uploading(id: UUID, filename: String, progress: Double)
    case failed(id: UUID, filename: String, caption: String?, sourceURL: URL, error: String)

    public var filename: String {
        switch self {
        case .uploading(_, let name, _), .failed(_, let name, _, _, _): name
        }
    }

    public var failureHeadline: String? {
        guard case .failed(_, let filename, _, _, _) = self else { return nil }
        return "\(filename) couldn’t upload. The original is still on your phone."
    }
}

extension GroupsModel {
    /// This phone's username, read from the rooms when the model hasn't cached it yet.
    func resolvedOwnUsername() async -> String? {
        if let ownUsername { return ownUsername }
        return await rooms.ownUsername
    }
}
