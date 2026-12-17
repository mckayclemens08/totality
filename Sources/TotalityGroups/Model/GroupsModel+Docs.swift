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

    func postDocSnapshotIfPossible(_ doc: GroupDoc, in group: Group) async throws {
        guard let docKind = doc.docKind, let host = docHosts[docKind] else { return }
        let history = try await rooms.historyForAccessCheck(of: doc.room)
        let state = GroupDocRoomState.reading(room: doc.room, history: history, in: group, doc: doc)
        guard !state.isVoided, !state.hasUnreadable, state.isComplete else { return }
        let payloads = try host.snapshotPayloads(room: doc.room, history: state.sanitizedHistory)
        for payload in payloads {
            try await rooms.post(payload, msgtype: SharedRoomMarker.groupDoc.messageType, to: doc.room)
        }
    }

    // MARK: - Pool top-up and claims

    /// Owner only: keeps up to two unclaimed doc pool rooms per group, holding only the owner and current admins.
    @discardableResult
    public func topUpDocPool(in shown: Group) async -> Bool {
        guard !isWorking, !closed, rooms.unavailableReason == nil else { return false }
        isWorking = true
        defer { isWorking = false }
        do {
            let pubHistory = try await rooms.publicationHistory(of: shown.room)
            guard pubHistory.isEncrypted, pubHistory.reachedStart,
                  let group = readGroup(pubHistory, room: shown.room), !group.hasUnreadable,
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
            await load()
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
        guard !isWorking, !closed else { return nil }
        isWorking = true
        defer { isWorking = false }
        do {
            let pubHistory = try await rooms.publicationHistory(of: shown.room)
            guard pubHistory.isEncrypted,
                  let group = readGroup(pubHistory, room: shown.room), !group.hasUnreadable,
                  let own = await rooms.ownUsername,
                  let ownRole = group.role(of: own), ownRole.manages else {
                notice = "Only admins and the owner can create docs."
                return nil
            }
            let groupMembers = try await rooms.freshMembers(of: group.room)
            let roster = groupMembers.map {
                GroupMember(username: $0.username, role: GroupRole(level: $0.level) ?? .guest, isInvited: $0.isInvited)
            }
            let effectiveGrants = restricted ? (grants ?? GroupDocGrants()) : nil
            if let effectiveGrants {
                guard validateGrants(effectiveGrants, roster: roster, callerRole: ownRole, currentOccupants: [], currentDocMembers: [], includesAllAdmins: true) != nil else {
                    return nil
                }
            }

            // Collect valid bound pool rooms in order.
            var candidates = group.docPool
            var attempted = Set<String>()
            var claimedRoom: String?
            var claimedDocID: UUID?
            var latestGroup = group

            while let pool = candidates.first {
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
                let docID = UUID()
                let order = (latestGroup.docs.map(\.order).max() ?? -1) + 1
                let listing = GroupPost.doc(pool.room, docKind: kind, restricted: restricted, order: order, docID: docID)
                do {
                    try await rooms.post(listing.encoded(), to: group.room)
                } catch SharedRoomError.deliveryUnknown {
                    // Check fresh publication history to establish whether our claim landed first.
                }
                let replayHistory = try await rooms.publicationHistory(of: group.room)
                guard replayHistory.isEncrypted, let updated = readGroup(replayHistory, room: group.room) else {
                    throw SharedRoomError.deliveryUnknown
                }
                latestGroup = updated
                if updated.docs.first(where: { $0.room == pool.room })?.docID == docID {
                    claimedRoom = pool.room
                    claimedDocID = docID
                    break
                }
                // Lost the race on this pool room: try remaining unclaimed pool rooms.
                candidates = updated.docPool.filter { !attempted.contains($0.room) }
            }

            guard let room = claimedRoom, let docID = claimedDocID else {
                notice = "New docs are ready again once the owner's phone is online."
                return nil
            }

            let freshRoster = try await rooms.freshMembers(of: group.room).map {
                GroupMember(username: $0.username, role: GroupRole(level: $0.level) ?? .guest, isInvited: $0.isInvited)
            }
            let beforeOccupants = try await rooms.channelOccupants(room)
            let beforeMembers = try await rooms.freshMembers(of: room)
            let expected: [String: Int]
            if let effectiveGrants {
                guard let validated = validateGrants(
                    effectiveGrants, roster: freshRoster, callerRole: ownRole,
                    currentOccupants: beforeOccupants, currentDocMembers: beforeMembers
                ) else {
                    return nil
                }
                expected = validated
            } else {
                expected = expectedDocLevels(for: freshRoster, restricted: false, grants: nil, docDefault: latestGroup.docDefault)
            }
            try await applyDocAudience(
                room: room, groupRoom: group.room, expected: expected,
                occupants: beforeOccupants, docMembers: beforeMembers, owner: latestGroup.owner
            )
            // Verify fresh occupants before forcing Megolm rotation and writing the first content.
            let afterOccupants = try await rooms.channelOccupants(room)
            let afterMembers = try await rooms.freshMembers(of: room)
            guard verifyDocAudience(occupants: afterOccupants, docMembers: afterMembers, expected: expected) else {
                notice = "Couldn’t verify who is in this doc. Try again."
                return nil
            }
            try await rooms.rotateSession(in: room)
            if let effectiveGrants {
                try await rooms.post(GroupDocGrantsPost(grants: effectiveGrants).encoded(), msgtype: SharedRoomMarker.groupDoc.messageType, to: room)
            }
            if let initialPayloads {
                for payload in try await initialPayloads(docID) {
                    try await rooms.post(payload, msgtype: SharedRoomMarker.groupDoc.messageType, to: room)
                }
            }
            await load()
            return room
        } catch {
            notice = Self.describe(error)
            return nil
        }
    }

    // MARK: - Restrict, Restore Inheritance, Set Doc Access, Doc Default

    /// Converts an inherited doc to restricted access. Kicks/downgrades excluded users and verifies fresh
    /// occupants BEFORE posting `restricted: true` in the group room, then re-verifies occupants and rotates Megolm.
    @discardableResult
    public func restrict(_ doc: GroupDoc, grants: GroupDocGrants, in shown: Group) async -> Bool {
        guard !isWorking, !closed else { return false }
        isWorking = true
        defer { isWorking = false }
        do {
            let pubHistory = try await rooms.publicationHistory(of: shown.room)
            guard pubHistory.isEncrypted,
                  let group = readGroup(pubHistory, room: shown.room), !group.hasUnreadable,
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
                  docRole.level >= GroupRole.manageLevel else {
                notice = state.isVoided ? GroupDocReplay.voidMessage : "Only doc managers can restrict this doc."
                return false
            }

            let roster = try await rooms.freshMembers(of: group.room).map {
                GroupMember(username: $0.username, role: GroupRole(level: $0.level) ?? .guest, isInvited: $0.isInvited)
            }
            let beforeOccupants = try await rooms.channelOccupants(liveDoc.room)
            let beforeMembers = try await rooms.freshMembers(of: liveDoc.room)

            guard let expected = validateGrants(
                grants, roster: roster, callerRole: ownRole,
                currentOccupants: beforeOccupants, currentDocMembers: beforeMembers
            ) else {
                return false
            }

            try await applyDocAudience(
                room: liveDoc.room, groupRoom: group.room, expected: expected,
                occupants: beforeOccupants, docMembers: beforeMembers, owner: group.owner
            )

            // Fail closed BEFORE posting `restricted: true` if any excluded user/admin remains.
            let afterOccupants = try await rooms.channelOccupants(liveDoc.room)
            let afterMembers = try await rooms.freshMembers(of: liveDoc.room)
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
                try await applyDocAudience(
                    room: liveDoc.room, groupRoom: group.room, expected: expected,
                    occupants: finalOccupants, docMembers: finalMembers, owner: group.owner
                )
                let recheckOccupants = try await rooms.channelOccupants(liveDoc.room)
                let recheckMembers = try await rooms.freshMembers(of: liveDoc.room)
                guard verifyDocAudience(occupants: recheckOccupants, docMembers: recheckMembers, expected: expected) else {
                    notice = "Someone joined while restricting this doc. Try again."
                    return false
                }
                try await rooms.rotateSession(in: liveDoc.room)
            }

            await load()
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
        guard !isWorking, !closed else { return false }
        isWorking = true
        defer { isWorking = false }
        do {
            let pubHistory = try await rooms.publicationHistory(of: shown.room)
            guard pubHistory.isEncrypted,
                  let group = readGroup(pubHistory, room: shown.room), !group.hasUnreadable,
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
                  docRole.level >= GroupRole.manageLevel else {
                notice = state.isVoided ? GroupDocReplay.voidMessage : "Only doc managers can change access."
                return false
            }

            let roster = try await rooms.freshMembers(of: group.room).map {
                GroupMember(username: $0.username, role: GroupRole(level: $0.level) ?? .guest, isInvited: $0.isInvited)
            }
            let beforeOccupants = try await rooms.channelOccupants(liveDoc.room)
            let beforeMembers = try await rooms.freshMembers(of: liveDoc.room)

            guard let expected = validateGrants(
                grants, roster: roster, callerRole: ownRole,
                currentOccupants: beforeOccupants, currentDocMembers: beforeMembers
            ) else {
                return false
            }

            try await applyDocAudience(
                room: liveDoc.room, groupRoom: group.room, expected: expected,
                occupants: beforeOccupants, docMembers: beforeMembers, owner: group.owner
            )

            let afterOccupants = try await rooms.channelOccupants(liveDoc.room)
            let afterMembers = try await rooms.freshMembers(of: liveDoc.room)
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
        guard !isWorking, !closed else { return false }
        isWorking = true
        defer { isWorking = false }
        do {
            let pubHistory = try await rooms.publicationHistory(of: shown.room)
            guard pubHistory.isEncrypted,
                  let group = readGroup(pubHistory, room: shown.room), !group.hasUnreadable,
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
                  docRole.level >= GroupRole.manageLevel else {
                notice = state.isVoided ? GroupDocReplay.voidMessage : "Only doc managers can restore inheritance."
                return false
            }

            let roster = try await rooms.freshMembers(of: group.room).map {
                GroupMember(username: $0.username, role: GroupRole(level: $0.level) ?? .guest, isInvited: $0.isInvited)
            }
            let expected = expectedDocLevels(for: roster, restricted: false, grants: nil, docDefault: group.docDefault)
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
            try await applyDocAudience(
                room: liveDoc.room, groupRoom: group.room, expected: expected,
                occupants: afterKickOccupants, docMembers: currentDocMembers, owner: group.owner
            )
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
        guard !isWorking, !closed else { return false }
        isWorking = true
        defer { isWorking = false }
        do {
            let pubHistory = try await rooms.publicationHistory(of: shown.room)
            guard pubHistory.isEncrypted,
                  let group = readGroup(pubHistory, room: shown.room), !group.hasUnreadable,
                  let own = await rooms.ownUsername,
                  group.role(of: own)?.manages == true else {
                notice = "Only admins and the owner can change doc defaults."
                return false
            }
            guard uncheckedInheritedOrPoolDocs(in: group, forLevel: GroupRole.member.rawValue).isEmpty else {
                notice = "Some docs haven't loaded on this phone yet. Try again."
                return false
            }

            try await rooms.post(
                GroupPost.group(
                    name: group.name, template: group.template, showStatus: group.showStatus,
                    adminTags: group.adminTags, docDefault: access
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
                        $0.level >= GroupRole.member.rawValue && $0.level < GroupRole.manageLevel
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
                                ($0.username.lowercased(), GroupMember(username: $0.username, role: GroupRole(level: $0.level) ?? .guest, isInvited: $0.isInvited))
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
        guard !closed else { throw SharedRoomError.notAllowed }
        let groupHistory = try await rooms.historyForAccessCheck(of: shown.room)
        guard let group = readGroup(groupHistory, room: shown.room),
              !group.listingIncomplete,
              let liveDoc = group.docs.first(where: { $0.room == doc.room }), !liveDoc.pool else {
            throw SharedRoomError.notAllowed
        }
        guard await rooms.isDocRoom(liveDoc.room) == true else { throw SharedRoomError.notAllowed }
        let history = try await rooms.historyForAccessCheck(of: liveDoc.room)
        let state = GroupDocRoomState.reading(room: liveDoc.room, history: history, in: group, doc: liveDoc)
        guard state.binding == .bound else { throw SharedRoomError.notAllowed }
        if state.isVoided {
            throw SharedRoomError.failed(GroupDocReplay.voidMessage)
        }
        return state
    }

    /// Posts a comment (`SharedRoomMarker.groupDocComment`) into a doc room after verifying `>= 25` live access.
    public func postDocComment(_ text: String, targetID: UUID? = nil, in doc: GroupDoc, group shown: Group) async throws {
        let state = try await readDoc(doc, in: shown)
        guard !state.isClosed, let own = await rooms.ownUsername else { throw SharedRoomError.notAllowed }
        let member = state.replay.sanitizedHistory.members.first { $0.username.lowercased() == own.lowercased() && !$0.isInvited }
        guard let member, member.level >= 25 else { throw SharedRoomError.notAllowed }
        let body = try GroupDocCommentPost(targetID: targetID, text: text).encoded()
        try await rooms.post(body, msgtype: SharedRoomMarker.groupDocComment, to: doc.room)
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
        let expected = expectedDocLevels(for: roster, restricted: true, grants: grants, docDefault: .edit)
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

    private func expectedDocLevels(
        for roster: [GroupMember],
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
                    if let level = docDefault.powerLevel { expected[handle] = level }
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

    private func applyDocAudience(
        room: String,
        groupRoom: String,
        expected: [String: Int],
        occupants: Set<String>,
        docMembers: [SharedRoomMember],
        owner: String?
    ) async throws {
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
                try? await rooms.remove(handle, from: room)
            }
        }
        // 2. Set levels for remaining occupants and invite missing ones.
        var invitedSomeone = false
        for (handle, targetLevel) in expected.sorted(by: { $0.key < $1.key }) {
            if handle == ownerHandle { continue }
            if occupants.contains(where: { $0.lowercased() == handle }) {
                if currentLevels[handle] != targetLevel {
                    try await rooms.setLevel(targetLevel, for: handle, in: room)
                }
            } else {
                try await rooms.invite(handle, level: targetLevel, to: room)
                invitedSomeone = true
            }
        }
        if invitedSomeone {
            try await rooms.post(GroupPost.docBinding(to: groupRoom).encoded(), msgtype: SharedRoomMarker.group.messageType, to: room)
        }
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
}
