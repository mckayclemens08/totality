import CryptoKit
import Foundation
import TotalityCore

/// Handing a group to a new owner (docs/groups-handover-design.md). A room's creator can never be replaced, so the
/// new owner's phone makes a new room for each of the group's, invites the same people and copies what a room is
/// read from. Every step is worked out again from the rooms themselves, so either phone can stop at any point.
extension GroupsModel {
    // MARK: Asking and answering

    public func accountDeletionBlockers(for username: String) -> [OwnedGroupBlocker]? {
        guard phase == .ready, !isIncomplete, ownUsername?.lowercased() == username.lowercased(),
              groups.allSatisfy({ !stale.contains($0.room) && !$0.listingIncomplete && $0.owner != nil }) else {
            return nil
        }
        return groups.filter { ownRole(in: $0) == .owner }
            .map { OwnedGroupBlocker(id: $0.room, name: $0.name) }
    }

    func takeHandoverRequest(for group: Group) -> Bool {
        guard requestedHandover == group.room else { return false }
        requestedHandover = nil
        guard let current = self.group(group.room) else { return false }
        return canHandOver(current)
    }

    func canHandOver(_ group: Group) -> Bool {
        guard ownRole(in: group) == .owner, !group.listingIncomplete, !stale.contains(group.room), group.handover?.lent == nil, lending[group.room] == nil else { return false }
        return switch group.handover?.phase {
        case .moving, .finished: false
        case .asked: group.handover?.hasExpired(at: .now) == true
        case .none?, .declined, nil: true
        }
    }

    /// Everyone who could own the group.
    func possibleOwners(of group: Group) -> [GroupMember] {
        group.members.filter { !$0.isInvited && $0.role != .owner && $0.role >= .member }
    }

    @discardableResult
    func handOver(_ shown: Group, to member: GroupMember) async -> Bool {
        guard !isWorking, let group = await current(shown), !isWorking else { return false }
        guard canHandOver(group), possibleOwners(of: group).contains(where: { $0.username == member.username }) else {
            notice = "@\(member.username) can’t be asked to own \(group.name) right now."
            return false
        }
        loadInviteLinks(for: group)
        if await say(.offer(UUID(), to: member.username, links: activeInviteLinks[group.room]?.isEmpty == false), in: group, after: {
            try await self.keepPosts(in: group.room, isRecorded: group.handover?.lockID != nil)
        }) {
            // Another of the owner's phones may have put it back just before the offer arrived.
            try? await keepPosts(in: group.room, isRecorded: self.group(group.room)?.handover?.lockID != nil)
            return true
        }
        // Now, or when the group is next opened.
        if let now = try? await handoverNow(of: group.room) { await takeBack(group.room, now) }
        return false
    }

    /// From before the offer until it's over, nobody but the owner can delete someone else's post in the group's own
    /// room. Admins could otherwise delete the one that calls it off. What it took before is said first, to be put back.
    private func keepPosts(in room: String, isRecorded: Bool) async throws {
        let before = try await rooms.power(of: room).rules.redact
        guard before < GroupRole.owner.rawValue else { return }
        if !isRecorded { try await post(.locked(UUID(), from: before), in: room) }
        try await rooms.change(RoomLevelChange(redact: GroupRole.owner.rawValue), in: room)
        guard try await rooms.power(of: room).rules.redact >= GroupRole.owner.rawValue else {
            throw SharedRoomError.failed("The server didn’t take the change. Try again.")
        }
    }

    @discardableResult
    func answerHandover(_ accepts: Bool, in shown: Group) async -> Bool {
        guard let group = group(shown.room), let handover = group.handover, let id = handover.id, handover.phase == .asked,
              handover.heir == ownUsername?.lowercased(), !handover.hasExpired(at: .now) else { return false }
        guard await say(accepts ? .accept(id) : .decline(id), in: group),
              let now = try? await handoverNow(of: group.room) else { return false }
        // It may have been called off a moment before this arrived.
        let took = now.id == id && (accepts ? now.phase == .moving || now.phase == .finished : now.phase == .declined)
        if !took { notice = "@\(handover.owner) called this off." }
        return took
    }

    /// Until the last step the group is still the old owner's, so they can always stop.
    @discardableResult
    func cancelHandover(in shown: Group) async -> Bool {
        guard let group = group(shown.room), let handover = group.handover, let id = handover.id,
              handover.phase == .asked || handover.phase == .moving, ownRole(in: group) == .owner else { return false }
        guard await say(.cancel(id), in: group), let now = try? await handoverNow(of: group.room) else { return false }
        // Too late once it has finished.
        guard now.phase != .finished, now.id != id else {
            notice = "\(group.name) has already moved to its new owner."
            return false
        }
        return true
    }

    func retryHandover(in shown: Group) async {
        if let missing = follows[shown.room]?.missing, !missing.isEmpty {
            await inviteMissing(missing, to: shown)
            return
        }
        handoverWork[shown.room] = nil
        leftBehind[shown.room] = nil
        await load()
        await moveGroups()
    }

    /// The old owner has seen who owns the group now.
    func stayAfterHandover(in group: Group) { follows[group.room]?.asksToStay = false }

    func dismissMissing(in group: Group) { follows[group.room]?.missing = [] }

    private func say(_ step: HandoverStep, in group: Group, after first: () async throws -> Void = {}) async -> Bool {
        guard !closed, !isWorking else { return false }
        isWorking = true
        defer { isWorking = false }
        do {
            try await first()
            try await post(step, in: group.room)
        } catch {
            notice = Self.describe(error)
            return false
        }
        await load()
        return true
    }

    private func post(_ step: HandoverStep, in room: String) async throws {
        try await rooms.post(step.encoded(), to: room)
    }

    /// The forum, calendar, wiki and docs are being copied. A change now could be left behind.
    func waitsForCopy(_ shown: Group) -> Bool {
        guard let handover = (group(shown.room) ?? shown).handover, handover.isCopying(at: .now) else { return false }
        notice = "\(shown.name) is moving to its new owner. Try again in a few minutes."
        return true
    }

    func checkNotCopying(_ shown: Group) throws {
        guard waitsForCopy(shown) else { return }
        throw SharedRoomError.failed(notice ?? "Try again in a few minutes.")
    }

    func handoverCard(for group: Group, now: Date = .now) -> GroupHandoverCard? {
        if let follow = follows[group.room], follow.isDone {
            if follow.asksToStay { return .finished(owner: follow.heir) }
            let here = Set(group.members.map { $0.username.lowercased() })
            let missing = follow.missing.map(\.username).filter { !here.contains($0) }
            if !missing.isEmpty { return .missing(missing) }
        }
        guard let handover = group.handover, let own = ownUsername?.lowercased() else { return nil }
        let isOwner = own == handover.owner
        if isOwner, handover.phase == .none, let lent = handover.lent ?? lending[group.room]?.values.first { return .takingBack(from: lent.to) }
        guard let heir = handover.heir else { return nil }
        guard isOwner || own == heir else { return nil }
        if handover.hasGap, handover.phase == .asked || handover.phase == .moving { return .broken(owner: handover.owner, canCancel: isOwner) }
        switch handover.phase {
        case .none, .finished:
            return nil
        case .asked:
            if handover.hasExpired(at: now) { return isOwner ? .unanswered(by: heir) : nil }
            return isOwner ? .waiting(for: heir, days: handover.daysLeft(at: now)) : .asked(by: handover.owner)
        case .declined:
            guard isOwner, let at = handover.declinedAt, now.timeIntervalSince(at) < GroupHandover.answerTime else { return nil }
            return .declined(by: heir)
        case .moving:
            let channels = group.channels.filter { !handover.left.contains($0.room) }
            let work = handoverWork[group.room]
            let moved = max(channels.count(where: { handover.moved[$0.room] != nil }), work?.moved ?? 0)
            if !isOwner, case .failed(let name) = work?.state { return .failed(name, moved: moved, of: channels.count) }
            return .moving(moved, of: channels.count, waitsFor: isOwner ? heir : work?.state == .waitsForOwner ? handover.owner : nil,
                           needsUpdate: tooOld(in: group, handover), isPaused: work?.state == .paused,
                           isElsewhere: work?.state == .otherDevice, canCancel: isOwner)
        }
    }

    // MARK: Following

    /// Which groups to show while some are being handed over.
    struct HandoverReading {
        var groups: [Group]
        /// Rooms that aren't a group to show yet, or no longer are.
        var hidden: Set<String> = []
        /// Unfinished groups' invitations, with who could have sent them.
        var invites: [String: Set<String>] = [:]

        func hides(_ invite: SharedRoomInvite) -> Bool {
            invite.inviter.map { invites[invite.room]?.contains($0.lowercased()) == true } ?? false
        }
    }

    /// The old group shows until its new owner says everything has moved and this phone can read the new one. A new
    /// room counts only if it shows that the new owner made it, for this handover, to follow this very room. An
    /// invitation that shows all of that is taken up without asking. Any other is a card like everyone else's.
    func settleHandovers(_ read: [Group], missed: [String], own: String?) async -> HandoverReading {
        var result = HandoverReading(groups: read)
        for old in read {
            guard let handover = old.handover else { continue }
            let managers = Set(old.members.filter { $0.role.manages && !$0.isInvited }.map { $0.username.lowercased() })
            let new = handover.moved[old.room]
            var unfinished = handover.abandoned
            if let new, handover.phase != .finished { unfinished.insert(new) }
            for room in unfinished { result.invites[room, default: []].formUnion(managers) }
            result.groups.removeAll { unfinished.contains($0.room) && managers.contains($0.owner?.lowercased() ?? "") }
            guard handover.phase == .finished, let new, let heir = handover.heir, let id = handover.lastID else { continue }
            func isRight(_ room: GroupSuccessor) -> Bool {
                room.maker.lowercased() == heir && room.old == old.room && room.handover == id && room.isEncrypted && room.isGroup
            }
            var isTaken = false
            if rooms.membership(in: new) == .invited, await rooms.inviter(of: new)?.lowercased() == heir,
               let shown = await rooms.successor(new), isRight(shown) {
                isTaken = true
                try? await rooms.accept(new)
            }
            // Not known yet isn't wrong: it's looked at again next time.
            guard rooms.membership(in: new) == .joined, let shown = await rooms.successor(new) else { continue }
            guard isRight(shown) else {
                if isTaken { try? await rooms.leave(new) }
                continue
            }
            var next = result.groups.first { $0.room == new }
            if next == nil, let history = try? await rooms.history(of: new) { next = readGroup(history, room: new) }
            guard let next, next.owner?.lowercased() == heir else { continue }
            result.groups.removeAll { $0.room == old.room || $0.room == new }
            result.groups.append(next)
            follow(old, to: next, handover, own: own?.lowercased())
        }
        let shown = Set(read.map(\.room))
        for room in missed {
            // The new owner's own phone is in the new rooms long before there's a group in them.
            guard let from = try? await rooms.predecessor(of: room), shown.contains(from),
                  let old = read.first(where: { $0.room == from }), old.handover?.phase != .finished || old.handover?.moved[from] != room
            else { continue }
            result.hidden.insert(room)
        }
        return result
    }

    /// Takes along what this phone keeps about the group. The rest needs the rooms and follows in `finishFollowing`.
    private func follow(_ old: Group, to new: Group, _ handover: GroupHandover, own: String?) {
        guard follows[new.room]?.isDone != true else { return }
        var follow = follows[new.room] ?? GroupFollow(old: old.room, heir: new.owner?.lowercased() ?? "", rooms: handover.moved)
        follow.rooms = handover.moved
        follow.verified.insert(old.room)
        follow.unverified = Set((old.channels + old.retired).map { .init(room: $0.room, isDoc: false, adminsOnly: $0.kind == .adminWiki) }
            + (old.docs + old.docPool + old.retiredDocs).map { .init(room: $0.room, isDoc: true, adminsOnly: false) })
        follow.oldOwner = handover.owner
        follow.isDone = true
        follow.chores.formUnion([.mutes, .answers, .oldLinks])
        if own == handover.owner { follow.chores.insert(.allowance) }
        if own == handover.owner, old.articles != nil { follow.chores.insert(.articles) }
        follow.asksToStay = own == handover.owner
        let ownLinks = inviteAccountID.flatMap { inviteKeychain?.createdLinks(account: $0, groupRoomId: old.room) } ?? []
        follow.hadLinks = !ownLinks.isEmpty
        follows[new.room] = follow
        handoverWork[old.room] = nil
        leftBehind[old.room] = nil
        // It's theirs now.
        lending[old.room] = nil
        for room in handover.moved.values where handoverCopies[room] != nil { handoverCopies[room] = nil }

        homeOrder = homeOrder.map { $0 == old.room ? new.room : $0 }
        if hiddenRooms.remove(old.room) != nil { hiddenRooms.insert(new.room) }
        if visibleLayers.remove(old.room) != nil { visibleLayers.insert(new.room) }
        if mutedLayers.remove(old.room) != nil { mutedLayers.insert(new.room) }
        if inheritedMutes[old.room] != nil, inheritedMutes[new.room] == nil { inheritedMutes[new.room] = [] }
        if let homeKey {
            defaults?.set(homeOrder, forKey: homeKey + ".order")
            defaults?.set(Array(hiddenRooms), forKey: homeKey + ".hidden")
        }
        defaults?.set(Array(visibleLayers), forKey: "groups.visible")
        defaults?.set(Array(mutedLayers), forKey: "groups.muted")
        defaults?.set(inheritedMutes, forKey: muteKey)
        if showingForum == old.room { showingForum = new.room }
        groupMoved?(old.room, new.room)
    }

    /// The room that follows this one now, or the room itself.
    public func latestRoom(_ asked: String) -> String {
        var room = asked
        // A group can be handed over more than once.
        for _ in 0..<follows.count {
            guard let next = follows.values.first(where: { $0.isDone && $0.rooms[room] != nil })?.rooms[room] else { break }
            room = next
        }
        return room
    }

    /// Where a channel's messages from before a handover are.
    func earlierRoom(of channel: GroupChannel, in group: Group) -> String? {
        follows[group.room]?.rooms.first { $0.value == channel.room && rooms.membership(in: $0.key) == .joined }?.key
    }

    /// Said where links are managed, and only to someone whose own links this phone has ended.
    func oldLinksEnded(in group: Group) -> Bool {
        follows[group.room].map { $0.hadLinks && !$0.chores.contains(.oldLinks) } ?? false
    }

    /// Looks at the rooms the old group listed, and keeps those whose own history says they're its rooms.
    private func verifyEarlierRooms(of room: String) async {
        guard let follow = follows[room], let owner = follow.oldOwner else { return }
        for listed in follow.unverified where rooms.membership(in: listed.room) == .joined && !closed {
            let isKind = await listed.isDoc ? rooms.isDocRoom(listed.room) : rooms.isChannelRoom(listed.room)
            guard let isKind else { continue }
            if isKind {
                guard let history = try? await rooms.historyForAccessCheck(of: listed.room) else { continue }
                switch Group.binding(history, to: follow.old, owner: owner, target: listed.isDoc ? .doc : .channel(adminsOnly: listed.adminsOnly)) {
                case .unknown: continue
                case .notBound: break
                case .bound: follows[room]?.verified.insert(listed.room)
                }
            }
            follows[room]?.unverified.remove(listed)
        }
    }

    private func finishFollowing() async {
        for (room, follow) in follows where follow.isDone && !closed {
            await verifyEarlierRooms(of: room)
            guard let group = groups.first(where: { $0.room == room }) else {
                // Out of the group is out of its earlier rooms too.
                if rooms.membership(in: room) == .left {
                    // Only this account can give the group's page to the new owner, and the old room says which it is.
                    if follow.chores.contains(.articles) {
                        guard await movePage(follow, to: room) else { continue }
                        follows[room]?.chores.remove(.articles)
                    }
                    await leaveEarlierRooms(of: room)
                }
                continue
            }
            guard !stale.contains(room) else { continue }
            for chore in GroupFollow.Chore.allCases where follow.chores.contains(chore) {
                let isDone = switch chore {
                case .mutes: await carryMutes(follow, to: group)
                case .answers: await carryAnswers(follow, to: group)
                case .oldLinks: await endOldLinks(follow)
                case .newLink: (try? await createInviteLink(for: group)) != nil
                case .allowance: await endAllowance(of: room)
                case .articles: await movePage(follow, to: room)
                }
                if isDone { follows[room]?.chores.remove(chore) }
            }
        }
    }

    private func leaveEarlierRooms(of room: String) async {
        guard let follow = follows[room] else { return }
        var isOut = true
        // The group's own room last, so a phone that stops here still knows the others.
        for old in follow.verified.subtracting([follow.old]).sorted() + [follow.old] {
            guard let membership = rooms.membership(in: old), membership != .left else { continue }
            if old == follow.old, !isOut { return }
            try? await rooms.leave(old)
            if rooms.membership(in: old) != .left { isOut = false }
        }
        // One it can't tell about yet is looked at again, and never left on a guess.
        if isOut, !follow.unverified.contains(where: { rooms.membership(in: $0.room) == .joined }) { follows[room] = nil }
    }

    /// Someone taken out of the group is taken out of its earlier rooms, as far as this account may. Their own phone
    /// leaves them as well.
    func removeFromEarlierRooms(_ handle: String, of group: Group) async {
        guard follows[group.room]?.isDone == true else { return }
        await verifyEarlierRooms(of: group.room)
        for room in follows[group.room]?.verified ?? [] where rooms.membership(in: room) == .joined {
            _ = await removeAndCheck(handle, from: room)
        }
    }

    private func carryMutes(_ follow: GroupFollow, to group: Group) async -> Bool {
        guard let muting else { return true }
        guard canMute else { return false }
        let byGroup = Set(inheritedMutes[follow.old] ?? [])
        for (old, new) in follow.rooms where !byGroup.contains(old) && muting.isRoomMuted(old) && !muting.isRoomMuted(new) {
            guard rooms.membership(in: new) == .joined else { return false }
            await muting.setRoomMuted(new, muted: true)
        }
        muteRevision += 1
        return true
    }

    /// A copy only reports what people answered. Each person's own phone says it again, so it counts as theirs.
    private func carryAnswers(_ follow: GroupFollow, to group: Group) async -> Bool {
        guard let channel = group.channels.first(where: { $0.kind == .calendar }),
              let old = follow.rooms.first(where: { $0.value == channel.room })?.key, let own = ownUsername,
              rooms.membership(in: old) == .joined, canPost(in: channel, of: group) else { return true }
        guard let calendar = try? await calendar(in: group), !calendar.hasUnreadable,
              let history = try? await rooms.history(of: old) else { return false }
        for item in GroupCalendar.reading(history).items.values {
            guard let answer = item.answers[own], let now = calendar.items[item.id], now.post.askAnswers == true, now.answers[own] == nil else { continue }
            guard let body = try? CalendarPost(kind: .rsvp, event: item.id, answer: answer).encoded(),
                  (try? await rooms.post(body, to: channel.room)) != nil else { return false }
        }
        return true
    }

    /// Nobody is brought along any more.
    private func endAllowance(of room: String) async -> Bool {
        var isDone = true
        for old in follows[room]?.verified ?? [] where rooms.membership(in: old) == .joined && follows[room]?.ended?.contains(old) != true {
            guard (try? await rooms.endMove(in: old)) != nil else {
                isDone = false
                continue
            }
            // Read first: changing it in place while it's still being read stops the app.
            let ended = (follows[room]?.ended ?? []).union([old])
            follows[room]?.ended = ended
        }
        // One that can't be checked yet may have it too, so this isn't over until they've all said whose they are.
        return isDone && follows[room]?.unverified.contains { rooms.membership(in: $0.room) == .joined } != true
    }

    private func endOldLinks(_ follow: GroupFollow) async -> Bool {
        // Without these this phone can't end a link, or even tell whether it has one. It isn't done until it can.
        guard let account = inviteAccountID, let inviteKeychain, let inviteService else { return false }
        var isDone = true
        for link in inviteKeychain.createdLinks(account: account, groupRoomId: follow.old) {
            if (try? await inviteService.revoke(linkId: link.id, groupRoomId: follow.old)) != nil {
                inviteKeychain.markRevoked(linkId: link.id, account: account)
            } else { isDone = false }
        }
        return isDone
    }

    private func inviteMissing(_ missing: [GroupFollow.Missing], to shown: Group) async {
        for person in missing {
            guard let group = group(shown.room), !group.members.contains(where: { $0.username.lowercased() == person.username }) else { continue }
            var role = GroupRole(level: person.level) ?? .guest
            if role == .admin, !group.roles.list.isEmpty { role = .member }
            // They come in with nothing, then get the role they had, never a Member's access in between.
            let custom = role == .member ? group.roles.assigned[person.username] : nil
            guard await invite(person.username, as: custom == nil ? role : .guest, to: group) else { continue }
            if let custom, let now = self.group(shown.room), let member = now.members.first(where: { $0.username.lowercased() == person.username }) {
                _ = await give(.custom(custom), to: member, in: now)
            }
        }
    }

    // MARK: Moving

    /// Runs after each load in the app, on the old and new owners' phones.
    public func moveGroups() async {
        guard !closed, phase == .ready, !movingGroups else { return }
        movingGroups = true
        defer { movingGroups = false }
        for shown in groups where !stale.contains(shown.room) {
            guard !closed, !isWorking, let own = ownUsername?.lowercased(), let handover = shown.handover else { continue }
            if own == handover.owner { await takeBack(shown.room, handover) }
            if handover.phase != .finished, handover.cancelled.values.contains(own) { await cleanUp(shown, handover, own: own) }
            switch handover.phase {
            case .moving where own == handover.owner: await help(shown, handover)
            case .moving where own == handover.heir: await move(shown)
            default: break
            }
        }
        await finishFollowing()
    }

    /// The old owner's phone lets the new owner into everything as an admin. Only it can, for a doc that leaves them out,
    /// and their phone has to read all of it to copy it. What they had is written down first, for `takeBack`. Another of
    /// the owner's phones may cancel at any point, so the room is asked before and after each thing given.
    private func help(_ shown: Group, _ handover: GroupHandover) async {
        guard let id = handover.id, let heir = handover.heir, !helpedHeirs.contains(id), !handover.hasGap else { return }
        let said = notice, report = accessReport, room = shown.room
        defer { (notice, accessReport) = (said, report) }
        func live() async throws -> (group: Group, handover: GroupHandover) {
            guard let group = readGroup(try await rooms.historyForAccessCheck(of: room), room: room), let now = group.handover,
                  now.phase == .moving, now.id == id, !now.hasGap, !closed else { throw HandoverStop.ended }
            return (group, now)
        }
        /// Written down here before anything is given, for `takeBackOwn`.
        func lend(_ lent: GroupHandover.Lent, _ give: () async -> Bool) async throws {
            writeDown(lent, for: id, in: room)
            _ = try await live()
            guard await give() else { throw HandoverStop.somethingChanged }
            _ = try await live()
        }
        do {
            var (group, now) = try await live()
            guard let person = group.members.first(where: { $0.username.lowercased() == heir && !$0.isInvited }) else { return }
            try await keepPosts(in: room, isRecorded: now.lockID != nil)
            var lent = now.lent ?? GroupHandover.Lent(to: heir)
            if lent.level == nil {
                (lent.level, lent.role) = (person.role.rawValue, person.customRole?.id)
                try await post(.lent(id, level: person.role.rawValue, role: person.customRole?.id), in: room)
            }
            writeDown(lent, for: id, in: room)
            // The server is told who accepted, or it would count everyone's invitations against the limit.
            (group, now) = try await live()
            for place in [room] + channels(of: group).map(\.room) + docs(of: group).map(\.room) {
                try await rooms.allowMove(by: heir, handover: id, until: .now + GroupHandover.moveTime, in: place)
            }
            if person.role != .admin { try await lend(lent) { await self.setRole(.admin, for: person, in: group) } }
            (group, now) = try await live()
            for doc in group.docs where !now.left.contains(doc.room) && now.moved[doc.room] == nil {
                let history = try await rooms.historyForAccessCheck(of: doc.room)
                let state = GroupDocRoomState.reading(room: doc.room, history: history, in: group, doc: doc)
                if state.binding == .notBound || state.isVoided || state.isClosed {
                    try await post(.left(id, doc.room), in: room)
                    continue
                }
                // A database's editors' views follow the database's own access.
                guard doc.restricted, doc.docKind?.isCompanion != true,
                      !history.members.contains(where: { $0.username.lowercased() == heir && $0.level >= GroupRole.manageLevel }) else { continue }
                guard state.binding == .bound, var grants = state.grants else { return }
                if lent.docs[doc.room] == nil {
                    let access = grants.userGrants[heir]
                    try await post(.lent(id, doc: doc.room, access: access), in: room)
                    lent.docs.updateValue(access, forKey: doc.room)
                }
                grants.userGrants[heir] = .edit
                let given = grants
                try await lend(lent) { await self.syncEditorViews(after: await self.setDocAccess(doc, grants: given, in: group), of: doc, in: group) }
            }
            // Finishes any room they aren't in yet, and sends them a copy of what came before they joined.
            try await lend(lent) { await self.invite(heir, as: .admin, to: group) }
            helpedHeirs.insert(id)
            settled(id, in: room)
        } catch {
            // Called off meanwhile, so what was just given goes straight back.
            if let now = try? await handoverNow(of: room) { await takeBack(room, now) }
        }
    }

    /// After a handover came to nothing, the old owner's phone gives the other person back exactly what they had, and
    /// lets people delete posts as before. What they opened meanwhile they've seen: the sheet says so before they're asked.
    private func takeBack(_ room: String, _ shown: GroupHandover) async {
        if shown.isOver(at: .now), shown.lent != nil || shown.lockID != nil { await takeBackShared(room) }
        if lending[room] != nil { await takeBackOwn(room) }
    }

    private func handoverNow(of room: String) async throws -> GroupHandover? {
        readGroup(try await rooms.historyForAccessCheck(of: room), room: room)?.handover
    }

    /// What's still written down from an earlier offer to the same person is what they really had. By this one they may
    /// have had what that one gave, so it only adds docs.
    func writeDown(_ lent: GroupHandover.Lent, for id: UUID, in room: String) {
        if let earlier = lending[room]?.first(where: { $0.key != id && $0.value.to == lent.to }) {
            lending[room]?[earlier.key]?.docs.merge(lent.docs) { first, _ in first }
        } else {
            lending[room, default: [:]][id] = lent
        }
    }

    private func settled(_ id: UUID, in room: String) {
        lending[room]?[id] = nil
        if lending[room]?.isEmpty == true { lending[room] = nil }
    }

    /// What this phone was still giving when a move was called off. `returned` may have been said by then, on another
    /// phone and too early, so what's written down here is what counts, whatever the room says about that offer.
    private func takeBackOwn(_ room: String) async {
        let said = notice, report = accessReport
        defer { (notice, accessReport) = (said, report) }
        for (id, lent) in lending[room] ?? [:] {
            guard !closed, let history = try? await rooms.historyForAccessCheck(of: room), let group = readGroup(history, room: room),
                  let now = group.handover, now.phase != .finished else { return }
            // They're to have it for now. What they had before this offer goes back when the later one is over too.
            if now.phase == .moving, now.id == id || now.heir == lent.to { continue }
            // Said for everyone first, by `takeBackShared`.
            if now.lent?.to == lent.to { continue }
            guard (try? await putBack(lent, in: group, onlyTaking: true)) == true else { continue }
            if now.phase != .moving {
                var isEnded = true
                for place in places(ofAll: group) where (try? await rooms.endMove(in: place)) == nil { isEnded = false }
                guard isEnded else { continue }
            }
            settled(id, in: room)
            await load()
        }
    }

    /// The group's rooms this phone is in.
    private func places(ofAll group: Group) -> [String] {
        ([group.room] + channels(of: group).map(\.room) + docs(of: group).map(\.room)).filter { rooms.membership(in: $0) == .joined }
    }

    private func takeBackShared(_ room: String) async {
        let said = notice, report = accessReport
        defer { (notice, accessReport) = (said, report) }
        func over() async throws -> (group: Group, handover: GroupHandover) {
            guard let group = readGroup(try await rooms.historyForAccessCheck(of: room), room: room), let now = group.handover,
                  now.isOver(at: .now), !closed else { throw HandoverStop.somethingChanged }
            return (group, now)
        }
        do {
            var (group, now) = try await over()
            if let lent = now.lent {
                guard try await putBack(lent, in: group) else { return }
                for place in places(ofAll: group) { try await rooms.endMove(in: place) }
                if let last = now.lastID { try await post(.returned(last), in: room) }
            }
            guard now.lockID != nil else { return await load() }
            guard !isWorking, !closed else { return }
            // Held while it's checked and changed, so an offer being made right now isn't left without it.
            isWorking = true
            defer { isWorking = false }
            (group, now) = try await over()
            if let level = now.lockedFrom, let id = now.lockID {
                if try await rooms.power(of: room).rules.redact != level { try await rooms.change(RoomLevelChange(redact: level), in: room) }
                guard try await rooms.power(of: room).rules.redact == level else { return }
                try await post(.unlocked(id), in: room)
            }
            await load()
        } catch {}
    }

    /// Whether everything is as it was before, read from the rooms again. It has to be so even if they've left the
    /// group: a doc's list still names them then, and every room still remembers their level.
    /// `onlyTaking` is for when that was done once already: it takes back what the move gave, and leaves alone anything
    /// the owner decided about them since.
    private func putBack(_ lent: GroupHandover.Lent, in shown: Group, onlyTaking: Bool = false) async throws -> Bool {
        guard unchecked(in: shown).isEmpty, uncheckedDocsForRemoval(in: shown).isEmpty else { return false }
        for (room, before) in lent.docs.sorted(by: { $0.key < $1.key }) {
            guard let doc = shown.docs.first(where: { $0.room == room }), doc.restricted else { continue }
            func list() async throws -> GroupDocGrants? {
                let state = GroupDocRoomState.reading(room: room, history: try await rooms.historyForAccessCheck(of: room), in: shown, doc: doc)
                if state.binding == .notBound || state.isVoided || state.isClosed { return nil }
                guard state.binding == .bound, let grants = state.grants else { throw HandoverStop.somethingChanged }
                return grants
            }
            guard var grants = try await list() else { continue }
            if onlyTaking, grants.userGrants[lent.to] != .edit { continue }
            // A list can't give anything to someone who isn't in the group, so for them only a refusal is put back.
            // Everyone else who has left is dropped for the same reason.
            let here = Set(try await rooms.freshMembers(of: shown.room).map { $0.username.lowercased() })
            let access = here.contains(lent.to) || before == .noAccess ? before : nil
            if grants.userGrants[lent.to] != access {
                grants.userGrants = grants.userGrants.filter { here.contains($0.key) || $0.value == .noAccess }
                grants.userGrants[lent.to] = access
                guard await syncEditorViews(after: await setDocAccess(doc, grants: grants, in: shown), of: doc, in: shown),
                      try await list()?.userGrants[lent.to] == access else { return false }
            }
        }
        // An admin already, they keep that.
        guard let level = lent.level, level < GroupRole.manageLevel else { return true }
        if let now = readGroup(try await rooms.historyForAccessCheck(of: shown.room), room: shown.room),
           let person = now.members.first(where: { $0.username.lowercased() == lent.to }), person.role == .admin {
            if let role = lent.role, now.roles.role(role) != nil {
                guard await give(.custom(role), to: person, in: now) else { return false }
            } else {
                // Without their role they'd be a Member, with more than it gave.
                guard await setRole(lent.role == nil ? GroupRole(level: level) ?? .guest : .guest, for: person, in: now) else { return false }
            }
        }
        // Whatever a change that stopped partway left. In a doc they start from nothing, and `raiseDocLevels` gives them
        // what they should have.
        let inDocs = Set((docs(of: shown) + poolDocs(of: shown) + retiredDocs(of: shown)).map(\.room))
        let isMember = try await rooms.freshMembers(of: shown.room).contains { $0.username.lowercased() == lent.to }
        for room in [shown.room] + (channels(of: shown) + retiredChannels(of: shown)).map(\.room) + inDocs.sorted()
        where rooms.membership(in: room) == .joined {
            func held() async throws -> (level: Int, isInside: Bool) {
                let power = try await rooms.power(of: room)
                return (power.rules.users.first { $0.key.lowercased() == lent.to }?.value ?? 0, power.members.contains { $0.username.lowercased() == lent.to })
            }
            var now = try await held()
            guard now.level >= GroupRole.manageLevel else { continue }
            if now.isInside, !isMember {
                guard await removeAndRotate(lent.to, from: room) else { return false }
                now = try await held()
            }
            guard !now.isInside || room != shown.room else { return false }
            let before = !now.isInside || inDocs.contains(room) ? 0 : lent.role == nil ? level : shown.roles.role(lent.role)?.level(inChannel: room) ?? 0
            try await rooms.change(RoomLevelChange(users: [lent.to: before]), in: room)
            guard try await held().level == before else { return false }
        }
        return true
    }

    private enum HandoverStop: Error {
        case waitsForOwner, invitesLater, somethingChanged, ended, otherDevice, oldApps
    }

    /// Admins whose app doesn't know handovers. It would take people with a custom role for Members in the new rooms
    /// and let them in further, so nothing moves until they've updated.
    private func tooOld(in group: Group, _ handover: GroupHandover) -> [String] {
        group.members.filter { $0.role.manages && !$0.isInvited }.map { $0.username.lowercased() }
            .filter { $0 != handover.owner && $0 != handover.heir && !group.knowsHandover.contains($0) }.sorted()
    }

    private func move(_ shown: Group) async {
        let room = shown.room
        if let retry = handoverWork[room]?.retry, retry > .now { return }
        handoverWork[room] = GroupHandoverWork()
        do {
            try await makeMove(room)
            handoverWork[room] = nil
        } catch {
            var work = handoverWork[room] ?? GroupHandoverWork()
            switch error as? HandoverStop {
            case .waitsForOwner:
                work.state = .waitsForOwner
            case .invitesLater:
                work.state = .paused
                work.retry = .now + 10 * 60
            case .somethingChanged:
                work.retry = .now + 2
            case .otherDevice:
                work.state = .otherDevice
                work.retry = .now + 60
            case .oldApps:
                // Asked once. Each one answers when it opens the group, and the next load carries on.
                if let id = group(room)?.handover?.id, askedForHandover.insert(id).inserted,
                   (try? await rooms.post(GroupPost.rolesAsked(UUID()).encoded(), to: room)) == nil { askedForHandover.remove(id) }
            case .ended:
                handoverWork[room] = nil
                return
            case nil:
                work.state = .failed(work.place ?? shown.name)
                work.retry = .now + 60
            }
            handoverWork[room] = work
            guard let retry = work.retry else { return }
            handoverRetry?.cancel()
            handoverRetry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(0, retry.timeIntervalSinceNow)))
                guard !Task.isCancelled else { return }
                await self?.load()
            }
            return
        }
        await load()
    }

    /// One of the group's rooms that needs a new one.
    private struct HandoverPlace {
        let room: String
        let kind: GroupRoomKind
        let name: String
        var channel: GroupChannel?
        var doc: GroupDoc?
    }

    /// The group as the server has it now, if this account is still the one moving it.
    private func movingGroup(_ room: String, heir: String) async throws -> (group: Group, handover: GroupHandover, id: UUID) {
        guard let group = readGroup(try await rooms.historyForAccessCheck(of: room), room: room) else { throw HandoverStop.waitsForOwner }
        guard !closed, let handover = group.handover, let id = handover.id, handover.phase == .moving, handover.heir == heir else {
            throw HandoverStop.ended
        }
        // A missing post may be the one that calls it off.
        guard !handover.hasGap else { throw HandoverStop.waitsForOwner }
        return (group, handover, id)
    }

    /// One device moves the group at a time. The room decides whose turn it is, by the server's own dates; this device
    /// counts from before it asked, on a clock that runs while it's asleep, so it always stops first.
    private func takeTurn(_ room: String, heir: String, for offer: UUID? = nil) async throws -> String {
        guard let device = await rooms.deviceID else { throw HandoverStop.waitsForOwner }
        let (_, now, id) = try await movingGroup(room, heir: heir)
        // Called off and offered again: what was being moved belongs to the first one.
        guard offer == nil || offer == id else { throw HandoverStop.somethingChanged }
        if let lease = now.lease, lease.device != device, lease.until > .now { throw HandoverStop.otherDevice }
        let asked = ContinuousClock.now
        try await post(.lease(id, device: device), in: room)
        let after = try await movingGroup(room, heir: heir)
        guard after.id == id, after.handover.lease?.device == device else {
            turns[room] = nil
            throw HandoverStop.otherDevice
        }
        turns[room] = HandoverTurn(offer: id, ends: asked + .seconds(GroupHandover.leaseTime))
        return device
    }

    /// Called before every change to the new rooms.
    private func keepTurn(_ room: String, heir: String) async throws {
        guard let turn = turns[room], turn.ends > .now else { throw HandoverStop.somethingChanged }
        guard ContinuousClock.now.duration(to: turn.ends) < .seconds(GroupHandover.leaseTime / 2) else { return }
        _ = try await takeTurn(room, heir: heir, for: turn.offer)
        // The phone may have slept while it asked.
        guard let renewed = turns[room], renewed.ends > .now else { throw HandoverStop.somethingChanged }
    }

    /// Asks the room as well, right before something is taken from someone: whether the move is still wanted, and
    /// still this device's. The phone may sleep while it waits for the answer, so its own clock is looked at last.
    func checkTurn(_ room: String, heir: String) async throws {
        try await keepTurn(room, heir: heir)
        let held = turns[room]
        let (_, now, id) = try await movingGroup(room, heir: heir)
        guard let device = await rooms.deviceID, now.lease?.device == device else { throw HandoverStop.otherDevice }
        guard let turn = held, turn.offer == id, turns[room] == turn, turn.ends > .now else { throw HandoverStop.somethingChanged }
    }

    /// The rooms this account made for these offers, by the room of the group's each one follows. A room says which it
    /// follows, so the offer and the maker have to match as well.
    private func roomsMade(for offers: Set<UUID>, following old: Set<String>, by own: String) async throws -> [String: [String]] {
        var found: [String: [String]] = [:]
        for (from, made) in try await rooms.successors(of: old) {
            for room in made {
                guard let shown = await rooms.successor(room), shown.maker.lowercased() == own, shown.old == from, offers.contains(shown.handover) else { continue }
                found[from, default: []].append(room)
            }
        }
        return found
    }

    private func places(in old: Group, _ handover: GroupHandover) -> [HandoverPlace] {
        let channels = old.channels.map {
            HandoverPlace(room: $0.room, kind: .channel, name: $0.kind == .text ? "#\($0.name)" : "the \($0.name.replacingOccurrences(of: "-", with: " "))", channel: $0)
        }
        let docs = old.docs.map { HandoverPlace(room: $0.room, kind: .doc, name: "a doc", doc: $0) }
        return (channels + docs).filter { !handover.left.contains($0.room) }
    }

    private func makeMove(_ room: String) async throws {
        guard let own = await resolvedOwnUsername()?.lowercased() else { throw HandoverStop.waitsForOwner }
        var (old, handover, id) = try await movingGroup(room, heir: own)
        guard old.role(of: own) == .admin, !old.listingIncomplete, !old.roles.isIncomplete else { throw HandoverStop.waitsForOwner }
        guard try await rooms.power(of: room).rules.redact >= GroupRole.owner.rawValue else { throw HandoverStop.waitsForOwner }
        guard tooOld(in: old, handover).isEmpty else { throw HandoverStop.oldApps }
        let device = try await takeTurn(room, heir: own)
        for left in try await closedRooms(old, handover) { try await post(.left(id, left), in: room) }
        (old, handover, id) = try await movingGroup(room, heir: own)
        guard turns[room]?.offer == id else { throw HandoverStop.somethingChanged }
        let open = Set(channels(of: old).map(\.room) + docs(of: old).map(\.room))
        let places = places(in: old, handover)
        guard places.allSatisfy({ open.contains($0.room) && rooms.membership(in: $0.room) == .joined }) else { throw HandoverStop.waitsForOwner }

        let made = try await roomsMade(for: [id], following: Set([room] + places.map(\.room)), by: own)
        func following(_ place: HandoverPlace, _ people: [String: Int]) async throws -> (room: String, isNew: Bool) {
            if let known = handover.moved[place.room] { return (known, false) }
            // One this phone made before it stopped.
            if let known = made[place.room]?.first(where: { !handover.abandoned.contains($0) }) { return (known, false) }
            try await keepTurn(room, heir: own)
            let new = try await rooms.allocate(place.kind, following: place.room, handover: id, levels: people,
                                                redact: place.kind == .group ? handover.lockedFrom.map { max($0, GroupRole.manageLevel) } : nil)
            try new.requireArrival()
            return (new.id, true)
        }

        // The group's own room comes first: a doc counts only for people the group has had. Nobody is asked into it
        // until everything else is there.
        let home = HandoverPlace(room: room, kind: .group, name: old.name)
        let everyone = try await people(of: home, in: old, handover)
        let newHome = try await following(home, everyone)
        _ = try await align(newHome.room, with: everyone, for: room, by: own, asks: false, isNew: newHome.isNew)
        for place in places {
            handoverWork[room]?.place = place.name
            let people = try await people(of: place, in: old, handover)
            let next = try await following(place, people)
            try await keepTurn(room, heir: own)
            _ = try await align(next.room, with: people, for: room, by: own, asks: true, isNew: next.isNew)
            if handover.moved[place.room] == nil { try await post(.moved(id, from: place.room, to: next.room, device: device), in: room) }
            if place.channel != nil { handoverWork[room]?.moved += 1 }
        }
        handoverWork[room]?.place = nil
        if handover.moved[room] == nil { try await post(.moved(id, from: room, to: newHome.room, device: device), in: room) }

        try await post(.copying(id, device: device), in: room)
        try? await Task.sleep(for: copyDelay)
        try await copyAndFinish(home, heir: own, device: device, made: made)
    }

    /// Everything a copy was made from. Which posts, not how many: one deleted and one written since is a change too.
    /// What someone may do decides which posts count, so that's in it as well.
    private struct HandoverSource: Equatable {
        var posts: [String] = []
        var levels: [[String: Int]] = []
        var people: [String: Int]
        var grants: GroupDocGrants?
        var accepted: Set<String> = []
        var editors: Set<String> = []
    }

    private func source(of place: HandoverPlace, _ history: SharedRoomHistory?, people: [String: Int], in old: Group) async throws -> HandoverSource {
        var source = HandoverSource(people: people)
        guard let history else { return source }
        for event in history.events {
            switch event {
            case .post(let id, _, _, _), .unreadable(let id, _, _): source.posts.append(id)
            case .roles(let levels): source.levels.append(levels)
            }
        }
        guard let doc = place.doc else { return source }
        let state = GroupDocRoomState.reading(room: doc.room, history: history, in: old, doc: doc)
        (source.grants, source.accepted) = (state.grants, state.replay.acceptedEventIDs)
        if doc.docKind?.isCompanion == true {
            source.grants = try await editorViewsAudience(of: doc, in: old).grants
            guard let database = old.docs.first(where: { editorViewsRoom(for: $0, in: old)?.room == doc.room }) else { throw HandoverStop.waitsForOwner }
            source.editors = try await databaseEditors(of: database, in: old)
        }
        return source
    }

    /// Copies until a whole look at the old rooms finds nothing new, so what an older app wrote meanwhile comes too.
    private func copyAndFinish(_ home: HandoverPlace, heir: String, device: String, made: [String: [String]]) async throws {
        var copied: [String: HandoverSource] = [:], gone = Set<String>(), details: GroupPost?
        for _ in 0..<5 {
            let (old, handover, id) = try await movingGroup(home.room, heir: heir)
            guard turns[home.room]?.offer == id else { throw HandoverStop.somethingChanged }
            guard tooOld(in: old, handover).isEmpty else { throw HandoverStop.oldApps }
            try await keepTurn(home.room, heir: heir)
            let places = places(in: old, handover)
            guard let newHome = handover.moved[home.room], places.allSatisfy({ handover.moved[$0.room] != nil }) else { throw HandoverStop.somethingChanged }
            let links = HandoverLinks(rooms: handover.moved, ids: companionIDs(in: old, handover))
            var isSame = true
            handoverWork[home.room]?.place = nil
            let everyone = try await people(of: home, in: old, handover)
            if try await align(newHome, with: everyone, for: home.room, by: heir, asks: true, isNew: false) { details = nil }
            for place in places {
                guard let next = handover.moved[place.room] else { continue }
                handoverWork[home.room]?.place = place.name
                let people = try await people(of: place, in: old, handover)
                if try await align(next, with: people, for: home.room, by: heir, asks: true, isNew: false) { copied[place.room] = nil }
                let isChat = place.channel?.kind == .text || place.channel?.kind == .voice
                let history = try await isChat ? nil : rooms.historyForAccessCheck(of: place.room)
                let source = try await source(of: place, history, people: people, in: old)
                guard copied[place.room] != source else { continue }
                isSame = false
                // Whatever a try that stopped partway left there would stand in for what's true now.
                try await clear(next, for: home.room, by: heir)
                if let parts = try await copy(place, history, from: old, home: newHome, handover, links) {
                    gone.remove(place.room)
                    for part in parts { try await write(part, to: next, for: home.room, by: heir) }
                } else { gone.insert(place.room) }
                copied[place.room] = source
            }
            handoverWork[home.room]?.place = nil
            let now = GroupPost.snapshot(of: newGroup(after: old, handover, without: gone))
            if details != now {
                isSame = false
                try await clear(newHome, for: home.room, by: heir)
                try await write(HandoverPart(body: now.encoded()), to: newHome, for: home.room, by: heir)
                details = now
            }
            guard isSame else { continue }
            // Kept before the last step, so a phone that stops here still knows who is missing and makes a new link.
            let skipped = leftBehind[home.room] ?? []
            follows[newHome] = GroupFollow(
                old: home.room, heir: heir, rooms: handover.moved, chores: handover.hadLinks ? [.newLink] : [],
                missing: old.members.filter { skipped.contains($0.username.lowercased()) }
                    .map { .init(username: $0.username.lowercased(), level: $0.role.rawValue) }
            )
            try await keepTurn(home.room, heir: heir)
            try await post(.finished(id, device: device), in: home.room)
            // It may have been called off, or its turn may have passed, a moment before. Only the room says who won, and
            // nothing is cleared away until it says this did.
            guard let after = readGroup(try await rooms.historyForAccessCheck(of: home.room), room: home.room)?.handover,
                  after.phase == .finished, after.lastID == id, after.moved == handover.moved else {
                follows[newHome] = nil
                throw HandoverStop.somethingChanged
            }
            turns[home.room] = nil
            await tidy(old, handover, made: made)
            return
        }
        throw HandoverStop.somethingChanged
    }

    /// Invitations to the old rooms nobody took up, and rooms made twice, end here. Nothing depends on it.
    private func tidy(_ old: Group, _ handover: GroupHandover, made: [String: [String]]) async {
        // Only the rooms this phone has seen are the group's.
        let known = [old.room] + channels(of: old).map(\.room) + docs(of: old).map(\.room)
        for member in old.members where member.isInvited && member.role < .admin {
            for room in known where handover.moved[room] != nil { _ = await removeAndCheck(member.username.lowercased(), from: room) }
        }
        for room in Set(made.values.flatMap { $0 }).subtracting(handover.moved.values) { try? await rooms.leave(room) }
    }

    /// After a move is called off, the phone that was making it empties and leaves the rooms it made for that very
    /// offer, to follow rooms it has seen are this group's.
    private func cleanUp(_ old: Group, _ handover: GroupHandover, own: String) async {
        let known = Set([old.room] + (channels(of: old) + retiredChannels(of: old)).map(\.room) + (docs(of: old) + retiredDocs(of: old)).map(\.room))
        let offers = Set(handover.cancelled.filter { $0.value == own }.keys)
        guard let made = try? await roomsMade(for: offers, following: known, by: own) else { return }
        for room in made.values.flatMap({ $0 }) {
            if await empty(room, except: own) { try? await rooms.leave(room) }
        }
        for room in made.values.flatMap({ $0 }) where handoverCopies[room] != nil { handoverCopies[room] = nil }
        // A new move under way keeps what it has.
        guard handover.phase != .moving else { return }
        handoverWork[old.room] = nil
        leftBehind[old.room] = nil
        turns[old.room] = nil
        if follows.contains(where: { $0.value.old == old.room && !$0.value.isDone }) {
            follows = follows.filter { $0.value.old != old.room || $0.value.isDone }
        }
    }

    /// Rooms with nothing anyone could still open: listed but not really this group's, closed, or changed outside Totality.
    /// Stops here, before anything is made, while this phone can't read all of the rest.
    private func closedRooms(_ old: Group, _ handover: GroupHandover) async throws -> [String] {
        var closed: [String] = []
        for channel in old.channels where !handover.left.contains(channel.room) {
            if mismatched.contains(Self.pair(old.room, channel)) {
                if handover.moved[channel.room] == nil { closed.append(channel.room) }
                continue
            }
            guard rooms.membership(in: channel.room) == .joined else { throw HandoverStop.waitsForOwner }
            guard channel.kind != .text, channel.kind != .voice else { continue }
            let history = try await rooms.historyForAccessCheck(of: channel.room)
            let isShort = switch channel.kind {
            case .forum: Forum.reading(history: history, group: old).hasUnreadable
            case .calendar: GroupCalendar.reading(history).hasUnreadable
            case .wiki, .adminWiki: Wiki.reading(history, adminsOnly: channel.kind == .adminWiki).hasUnreadable
            default: false
            }
            if isShort { throw HandoverStop.waitsForOwner }
        }
        for doc in old.docs where !handover.left.contains(doc.room) {
            let isNew = handover.moved[doc.room] == nil
            if mismatched.contains(Self.docPair(old.room, doc)) {
                if isNew { closed.append(doc.room) }
                continue
            }
            guard rooms.membership(in: doc.room) == .joined else { throw HandoverStop.waitsForOwner }
            let state = GroupDocRoomState.reading(room: doc.room, history: try await rooms.historyForAccessCheck(of: doc.room), in: old, doc: doc)
            let isCompanion = doc.docKind?.isCompanion == true
            let isBlank = !state.replay.isComplete && !state.replay.hasUncoveredGap && !isCompanion
            if state.binding == .bound, state.isVoided || state.isClosed || isBlank {
                if isNew { closed.append(doc.room) }
            } else if !isCompanion, state.binding != .bound || !state.replay.isWhole {
                throw HandoverStop.waitsForOwner
            }
        }
        return closed
    }

    // MARK: Who goes where

    /// Everyone, as they'll be in the new group: the new owner in charge, the old one an admin.
    private func roster(after old: Group, _ handover: GroupHandover) -> [GroupMember] {
        let skipped = leftBehind[old.room] ?? []
        return old.members.compactMap { member in
            let handle = member.username.lowercased()
            if handle == handover.heir { return GroupMember(username: member.username, role: .owner) }
            if handle == handover.owner { return GroupMember(username: member.username, role: .admin) }
            if skipped.contains(handle) || old.roles.removed[handle] != nil { return nil }
            // They can't say yet whether their app would undo what's moved, so the new owner makes them an admin again.
            if member.role == .admin, member.isInvited, !old.knowsHandover.contains(handle) {
                return GroupMember(username: member.username, role: .member, isInvited: true)
            }
            // On their way to Guest, so they arrive as one.
            return old.roles.lowering.contains(handle) ? GroupMember(username: member.username, role: .guest, isInvited: member.isInvited) : member
        }
    }

    /// Everyone but the new owner who belongs in the room that follows, with their level there.
    private func people(of place: HandoverPlace, in old: Group, _ handover: GroupHandover) async throws -> [String: Int] {
        let roster = roster(after: old, handover)
        var levels: [String: Int] = [:]
        if let doc = place.doc, doc.docKind?.isCompanion == true {
            // Its own list may be behind the database's, or someone may be on their way out of it.
            let audience = try await editorViewsAudience(of: doc, in: old)
            levels = expectedDocLevels(for: roster.filter { audience.levels[$0.username.lowercased()] != nil }, in: doc.room, restricted: true,
                                       grants: self.grants(audience.grants, for: roster, handover), docDefault: old.docDefault)
        } else if let doc = place.doc {
            var grants: GroupDocGrants?
            if doc.restricted {
                let history = try await rooms.historyForAccessCheck(of: doc.room)
                grants = self.grants(GroupDocRoomState.reading(room: doc.room, history: history, in: old, doc: doc).grants, for: roster, handover)
            }
            levels = expectedDocLevels(for: roster, in: doc.room, restricted: doc.restricted, grants: grants, docDefault: old.docDefault)
        } else {
            let people = Dictionary(roster.map { ($0.username.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
            for person in try await rooms.freshMembers(of: place.room) {
                let handle = person.username.lowercased()
                guard let member = people[handle] else { continue }
                if member.role == .admin { levels[handle] = GroupRole.admin.rawValue; continue }
                if let channel = place.channel {
                    guard !old.roles.lowering.contains(handle), channel.kind != .adminWiki else { continue }
                    if let role = member.customRole {
                        levels[handle] = role.level(inChannel: channel.room)
                        continue
                    }
                }
                levels[handle] = min(person.level, member.customRole?.groupLevel ?? member.role.rawValue)
            }
        }
        if let heir = handover.heir { levels[heir] = nil }
        return levels
    }

    private func editorViewsAudience(of doc: GroupDoc, in old: Group) async throws -> EditorViewsAudience {
        guard let database = old.docs.first(where: { editorViewsRoom(for: $0, in: old)?.room == doc.room }) else { throw HandoverStop.waitsForOwner }
        let audience = try await editorViewsAudience(doc, of: database, in: old)
        guard audience.isCertain else { throw HandoverStop.waitsForOwner }
        return audience
    }

    private func grants(_ now: GroupDocGrants?, for roster: [GroupMember], _ handover: GroupHandover) -> GroupDocGrants {
        var grants = now ?? GroupDocGrants()
        let people = Set(roster.map { $0.username.lowercased() })
        grants.userGrants = grants.userGrants.filter { people.contains($0.key) && $0.key != handover.heir }
        grants.userGrants[handover.owner] = .edit
        return grants
    }

    /// Makes a new room hold just these people at these levels. Says whether anyone was asked in, because they can't
    /// open what was posted before.
    private func align(_ room: String, with people: [String: Int], for old: String, by heir: String, asks: Bool, isNew: Bool) async throws -> Bool {
        let power = try await rooms.power(of: room)
        let own = await resolvedOwnUsername()?.lowercased()
        let here = Set(power.members.map { $0.username.lowercased() })
        for person in here.subtracting(people.keys) where person != own {
            // Nothing else is waited for between the check and the removal.
            try await checkTurn(old, heir: heir)
            try? await rooms.remove(person, from: room)
            guard try await !rooms.freshMembers(of: room).contains(where: { $0.username.lowercased() == person }) else { throw SharedRoomError.notAllowed }
            try await rooms.rotateSession(in: room)
        }
        let listed = Dictionary(power.rules.users.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: max)
        var change = RoomLevelChange()
        for (person, level) in people where listed[person] != level { change.users[person] = level }
        // A room keeps the level of someone who isn't in it.
        for (person, level) in listed where people[person] == nil && person != own && level != 0 { change.users[person] = 0 }
        if !change.isEmpty {
            try await checkTurn(old, heir: heir)
            try await rooms.change(change, in: room)
        }
        guard asks else { return false }
        var asked = false
        for person in people.keys.sorted() where !here.contains(person) && leftBehind[old]?.contains(person) != true {
            // Someone who turned the new room down, or left it, isn't asked again.
            if !isNew, try await rooms.lastMembershipEvent(of: person, in: room) != nil { continue }
            try await keepTurn(old, heir: heir)
            switch try await rooms.bringAlong(person, to: room) {
            case .invited: asked = true
            case .refused: leftBehind[old, default: []].insert(person)
            case .later: throw HandoverStop.invitesLater
            }
        }
        return asked
    }

    // MARK: Copying

    /// One post for a new room.
    private struct HandoverPart {
        let body: String
        var type: String?
    }

    private static func digest(_ body: String) -> String { Data(SHA256.hash(data: Data(body.utf8))).base64EncodedString() }

    /// Writes down what it's about to post, then posts it. The other way round, a phone that stopped in between wouldn't
    /// know the post for its own.
    private func write(_ part: HandoverPart, to room: String, for old: String, by heir: String) async throws {
        try await keepTurn(old, heir: heir)
        handoverCopies[room, default: []].append(Self.digest(part.body))
        if let type = part.type { try await rooms.post(part.body, msgtype: type, to: room) } else { try await rooms.post(part.body, to: room) }
    }

    /// Takes away what this phone copied before, and nothing else. Copies another device began stay, and so does the
    /// move: it carries on there, or the old owner calls it off.
    private func clear(_ room: String, for old: String, by heir: String) async throws {
        let written = Set(handoverCopies[room] ?? [])
        var ids: [String] = []
        for event in try await rooms.historyForAccessCheck(of: room).events {
            switch event {
            case .post(let id, let sender, _, let body) where sender.lowercased() == heir:
                guard written.contains(Self.digest(body)) else { throw HandoverStop.otherDevice }
                ids.append(id)
            case .unreadable(_, let sender, _) where sender.lowercased() == heir: throw HandoverStop.otherDevice
            default: break
            }
        }
        if !ids.isEmpty { try await checkTurn(old, heir: heir) }
        for id in ids {
            try await keepTurn(old, heir: heir)
            try await rooms.redact(id, in: room)
        }
        handoverCopies[room] = nil
    }

    /// A database's editors' views are found by an ID made from the database's room, which changes.
    private func companionIDs(in old: Group, _ handover: GroupHandover) -> [UUID: UUID] {
        var ids: [UUID: UUID] = [:]
        for database in old.docs {
            guard let id = database.docID, let next = handover.moved[database.room],
                  let views = editorViewsRoom(for: database, in: old)?.docID else { continue }
            ids[views] = GroupDocKind.editorViewsID(for: id, in: next)
        }
        return ids
    }

    /// The new group: the same details, channels, docs and roles, about the new rooms.
    private func newGroup(after old: Group, _ handover: GroupHandover, without closed: Set<String>) -> Group {
        let ids = companionIDs(in: old, handover)
        var group = Group(
            room: handover.moved[old.room] ?? old.room, name: old.name, template: old.template, showStatus: old.showStatus,
            channels: old.channels.compactMap { channel in
                handover.moved[channel.room].map { GroupChannel(room: $0, name: channel.name, order: channel.order, kind: channel.kind) }
            }, members: []
        )
        group.docDefault = old.docDefault
        group.docs = old.docs.compactMap { doc in
            guard !closed.contains(doc.room), let room = handover.moved[doc.room] else { return nil }
            return GroupDoc(room: room, docKind: doc.docKind, restricted: doc.restricted, order: doc.order,
                            docID: doc.docID.map { ids[$0] ?? $0 })
        }
        group.adminTags = old.adminTags
        group.isPublic = old.isPublic
        group.summary = old.summary
        // The same page. It stays the old owner's until this is finished (`movePage`).
        group.articles = old.articles
        group.roles = old.roles.moved(to: handover.moved, people: Set(old.members.map { $0.username.lowercased() }))
        return group
    }

    /// What the new room is read from: whose it is, then a copy that keeps who wrote what. Chats start empty and
    /// their earlier messages stay where they were. Nil for a doc that has been closed meanwhile.
    private func copy(_ place: HandoverPlace, _ history: SharedRoomHistory?, from old: Group, home: String,
                      _ handover: GroupHandover, _ links: HandoverLinks) async throws -> [HandoverPart]? {
        if let doc = place.doc, let history {
            return try await copyDoc(doc, history, from: old, home: home, handover, links)
        }
        guard let channel = place.channel else { return [] }
        let binding = HandoverPart(body: try GroupPost.binding(to: home, kind: channel.kind).encoded())
        guard let history else { return [binding] }
        let parts: [String]
        switch channel.kind {
        case .forum:
            let forum = Forum.reading(history: history, group: old)
            guard !forum.hasUnreadable else { throw SharedRoomError.notAllowed }
            parts = try forum.snapshots(following: links)
        case .calendar:
            let calendar = GroupCalendar.reading(history)
            guard !calendar.hasUnreadable else { throw SharedRoomError.notAllowed }
            parts = try calendar.snapshots(following: links)
        case .wiki, .adminWiki:
            let wiki = Wiki.reading(history, adminsOnly: channel.kind == .adminWiki)
            guard !wiki.hasUnreadable else { throw SharedRoomError.notAllowed }
            parts = try wiki.snapshots(following: links)
        default:
            parts = []
        }
        return [binding] + parts.map { HandoverPart(body: $0) }
    }

    private func copyDoc(_ doc: GroupDoc, _ history: SharedRoomHistory, from old: Group, home: String,
                         _ handover: GroupHandover, _ links: HandoverLinks) async throws -> [HandoverPart]? {
        let state = await vouched(GroupDocRoomState.reading(room: doc.room, history: history, in: old, doc: doc))
        // Not being able to read whose it is doesn't make it gone.
        guard state.binding != .unknown else { throw HandoverStop.waitsForOwner }
        guard state.binding == .bound, !state.isVoided, !state.isClosed else { return nil }
        guard let host = doc.docKind.flatMap({ docHosts[$0] }) else { throw SharedRoomError.notAllowed }
        var replay = state.replay
        if doc.docKind?.isCompanion == true {
            guard let database = old.docs.first(where: { editorViewsRoom(for: $0, in: old)?.room == doc.room }) else { throw HandoverStop.waitsForOwner }
            let views = Self.editorViews(replay, from: try await databaseEditors(of: database, in: old), docID: doc.docID)
            replay = views.kept.isWhole ? views.kept : views.repaired
        } else {
            guard replay.isWhole else { throw SharedRoomError.notAllowed }
        }
        let type = SharedRoomMarker.groupDoc.messageType
        var parts = [HandoverPart(body: try GroupPost.docBinding(to: home).encoded(), type: SharedRoomMarker.group.messageType)]
        if doc.restricted {
            let now = try await doc.docKind?.isCompanion == true ? editorViewsAudience(of: doc, in: old).grants : state.grants
            let grants = grants(now, for: roster(after: old, handover), handover)
            parts.append(HandoverPart(body: try GroupDocGrantsPost(grants: grants).encoded(), type: type))
        }
        // Views nobody has vouched for start again, as they would on any admin's phone.
        guard replay.isWhole else { return parts }
        let payloads = try host.handoverPayloads(room: doc.room, replay: replay)
        guard !payloads.isEmpty else { throw SharedRoomError.notAllowed }
        parts += payloads.map { HandoverPart(body: links.apply($0), type: type) }
        // A comment stays word for word, so it can be held against the one it was copied from. Its links still open what
        // followed: see `latestRoom`.
        parts += try host.handoverComments(room: doc.room, replay: replay).map {
            HandoverPart(body: try GroupDocCopiedComment($0, in: doc.room).encoded(), type: type)
        }
        return parts
    }

    // MARK: Whose words a copied comment is

    /// A copied comment is its writer's only when this phone finds that very comment in the room this doc came from.
    /// Otherwise it stays what the replay makes of it: the words of whoever posted the copy.
    func vouched(_ state: GroupDocRoomState) async -> GroupDocRoomState {
        guard state.comments.contains(where: { $0.origin != nil }) else { return state }
        var comments = state.comments
        for index in comments.indices {
            guard let origin = comments[index].origin, latestRoom(origin.room) == state.room, origin.room != state.room else { continue }
            if earlierComments[origin.room] == nil, rooms.membership(in: origin.room) == .joined,
               let history = try? await rooms.historyForAccessCheck(of: origin.room) {
                earlierComments[origin.room] = Self.comments(in: history)
            }
            guard let real = earlierComments[origin.room]?[origin.event] else { continue }
            comments[index] = comments[index].vouched(by: real)
        }
        return GroupDocRoomState(room: state.room, binding: state.binding, grants: state.grants, grantsAreFirstOrOwners: state.grantsAreFirstOrOwners, replay: state.replay.showing(comments))
    }

    private static func comments(in history: SharedRoomHistory) -> [String: GroupDocComment] {
        var found: [String: GroupDocComment] = [:]
        for case .post(let id, let sender, let date, let body) in history.events {
            if let post = GroupDocCommentPost.decode(body) {
                found[id] = GroupDocComment(id: id, targetID: post.targetID ?? post.taskID, author: sender, date: date, text: post.text)
            } else if let copy = GroupDocCopiedComment.decode(body) {
                // Copied more than once, and never vouched for: the copier's words.
                found[id] = GroupDocComment(id: id, targetID: copy.targetID, author: sender, date: date, text: copy.text)
            }
        }
        return found
    }
}
