import Foundation
import TotalityCore

/// Handing a group to a new owner (docs/groups-handover-design.md). A room's creator can never be replaced, so the
/// new owner's phone makes a new room for each of the group's, invites the same people and copies what a room is
/// read from. Every step is worked out again from the rooms themselves, so either phone can stop at any point.
extension GroupsModel {
    // MARK: Asking and answering

    func canHandOver(_ group: Group) -> Bool {
        guard ownRole(in: group) == .owner, !group.listingIncomplete, !stale.contains(group.room) else { return false }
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
        return await say(.offer(UUID(), to: member.username, links: activeInviteLinks[group.room]?.isEmpty == false), in: group)
    }

    @discardableResult
    func answerHandover(_ accepts: Bool, in shown: Group) async -> Bool {
        guard let group = group(shown.room), let handover = group.handover, let id = handover.id, handover.phase == .asked,
              handover.heir == ownUsername?.lowercased(), !handover.hasExpired(at: .now) else { return false }
        return await say(accepts ? .accept(id) : .decline(id), in: group)
    }

    /// Until the last step the group is still the old owner's, so they can always stop.
    @discardableResult
    func cancelHandover(in shown: Group) async -> Bool {
        guard let group = group(shown.room), let handover = group.handover, let id = handover.id,
              handover.phase == .asked || handover.phase == .moving, ownRole(in: group) == .owner else { return false }
        return await say(.cancel(id), in: group)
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

    private func say(_ step: HandoverStep, in group: Group) async -> Bool {
        guard !closed, !isWorking else { return false }
        isWorking = true
        defer { isWorking = false }
        do {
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
        guard let handover = group.handover, let heir = handover.heir, let own = ownUsername?.lowercased() else { return nil }
        let isOwner = own == handover.owner
        guard isOwner || own == heir else { return nil }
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
                           isPaused: work?.state == .paused, canCancel: isOwner)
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
    /// room counts only if the server says the new owner made it, or asked this person in.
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
            guard handover.phase == .finished, let new, let heir = handover.heir else { continue }
            if rooms.membership(in: new) == .invited, let inviter = await rooms.inviter(of: new), inviter.lowercased() == heir,
               await rooms.isGroupInvite(for: SharedRoomInvite(room: new, inviter: inviter, date: nil)) {
                try? await rooms.accept(new)
            }
            guard rooms.membership(in: new) == .joined else { continue }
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
            guard let from = await rooms.predecessor(of: room), shown.contains(from),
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
        follow.others = (old.retired.map(\.room) + (old.docs + old.docPool + old.retiredDocs).map(\.room)).filter { handover.moved[$0] == nil }
        follow.isDone = true
        follow.chores.formUnion([.mutes, .answers, .oldLinks])
        follow.asksToStay = own == handover.owner
        let ownLinks = inviteAccountID.flatMap { inviteKeychain?.createdLinks(account: $0, groupRoomId: old.room) } ?? []
        follow.hadLinks = !ownLinks.isEmpty || (own == handover.heir && handover.hadLinks)
        follows[new.room] = follow
        handoverWork[old.room] = nil
        leftBehind[old.room] = nil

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

    /// Said where links are managed, and only to someone whose own links ended.
    func oldLinksEnded(in group: Group) -> Bool { follows[group.room]?.hadLinks == true }

    private func finishFollowing() async {
        for (room, follow) in follows where follow.isDone && !closed {
            guard let group = groups.first(where: { $0.room == room }) else {
                // Out of the group is out of its earlier rooms too.
                if rooms.membership(in: room) == .left { await leaveEarlierRooms(follow, of: room) }
                continue
            }
            guard !stale.contains(room) else { continue }
            for chore in GroupFollow.Chore.allCases where follow.chores.contains(chore) {
                let isDone = switch chore {
                case .mutes: await carryMutes(follow, to: group)
                case .answers: await carryAnswers(follow, to: group)
                case .oldLinks: await endOldLinks(follow)
                case .newLink: (try? await createInviteLink(for: group)) != nil
                }
                if isDone { follows[room]?.chores.remove(chore) }
            }
        }
    }

    private func leaveEarlierRooms(_ follow: GroupFollow, of room: String) async {
        var isOut = true
        // The group's own room last, so a phone that stops here still knows the others.
        for old in follow.rooms.keys.filter({ $0 != follow.old }).sorted() + follow.others + [follow.old] {
            guard let membership = rooms.membership(in: old), membership != .left else { continue }
            if old == follow.old, !isOut { return }
            try? await rooms.leave(old)
            if rooms.membership(in: old) != .left { isOut = false }
        }
        if isOut { follows[room] = nil }
    }

    /// Someone taken out of the group is taken out of its earlier rooms, as far as this account may. Their own phone
    /// leaves them as well.
    func removeFromEarlierRooms(_ handle: String, of group: Group) async {
        guard let follow = follows[group.room], follow.isDone else { return }
        for room in Array(follow.rooms.keys) + follow.others where rooms.membership(in: room) == .joined {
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

    private func endOldLinks(_ follow: GroupFollow) async -> Bool {
        guard let account = inviteAccountID, let inviteKeychain, let inviteService else { return true }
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
            switch handover.phase {
            case .moving where own == handover.owner: await help(shown, handover)
            case .moving where own == handover.heir: await move(shown)
            case .none, .asked, .declined: if handover.wasCancelled, own != handover.owner { await cleanUp(shown, handover, own: own) }
            default: break
            }
        }
        await finishFollowing()
    }

    /// The old owner's phone lets the new owner into everything as an admin. Only it can, for a doc that leaves them out.
    private func help(_ shown: Group, _ handover: GroupHandover) async {
        guard let id = handover.id, let heir = handover.heir, !helpedHeirs.contains(id),
              let person = shown.members.first(where: { $0.username.lowercased() == heir && !$0.isInvited }) else { return }
        let said = notice, report = accessReport
        defer { (notice, accessReport) = (said, report) }
        if person.role != .admin {
            guard await setRole(.admin, for: person, in: shown) else { return }
        }
        guard let group = group(shown.room) else { return }
        for doc in group.docs where !handover.left.contains(doc.room) && handover.moved[doc.room] == nil {
            guard let history = try? await rooms.historyForAccessCheck(of: doc.room) else { return }
            let state = GroupDocRoomState.reading(room: doc.room, history: history, in: group, doc: doc)
            if state.binding == .notBound || state.isVoided || state.isClosed {
                guard (try? await post(.left(id, doc.room), in: group.room)) != nil else { return }
                continue
            }
            // A database's editors' views follow the database's own access.
            guard doc.restricted, doc.docKind?.isCompanion != true,
                  !history.members.contains(where: { $0.username.lowercased() == heir && $0.level >= GroupRole.manageLevel }) else { continue }
            var grants = state.grants ?? GroupDocGrants()
            grants.userGrants[heir] = .edit
            guard await syncEditorViews(after: await setDocAccess(doc, grants: grants, in: group), of: doc, in: group) else { return }
        }
        // Finishes any room they aren't in yet, and sends them a copy of what came before they joined.
        if await invite(heir, as: .admin, to: group) { helpedHeirs.insert(id) }
    }

    private enum HandoverStop: Error {
        case waitsForOwner, invitesLater, somethingChanged, ended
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
        return (group, handover, id)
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
        for left in try await closedRooms(old, handover) { try await post(.left(id, left), in: room) }
        (old, handover, id) = try await movingGroup(room, heir: own)
        let open = Set(channels(of: old).map(\.room) + docs(of: old).map(\.room))
        let places = places(in: old, handover)
        guard places.allSatisfy({ open.contains($0.room) && rooms.membership(in: $0.room) == .joined }) else { throw HandoverStop.waitsForOwner }

        let made = try await rooms.successors(of: Set([room] + places.map(\.room)))
        func following(_ place: HandoverPlace, _ people: [String: Int]) async throws -> (room: String, isNew: Bool) {
            if let known = handover.moved[place.room] { return (known, false) }
            // One this phone made before it stopped.
            if let known = made[place.room]?.first(where: { !handover.abandoned.contains($0) }) { return (known, false) }
            let new = try await rooms.allocate(place.kind, following: place.room, levels: people)
            try new.requireArrival()
            return (new.id, true)
        }

        // The group's own room comes first: a doc counts only for people the group has had. Nobody is asked into it
        // until everything else is there.
        let home = HandoverPlace(room: room, kind: .group, name: old.name)
        let everyone = try await people(of: home, in: old, handover)
        let newHome = try await following(home, everyone)
        _ = try await align(newHome.room, with: everyone, for: room, asks: false, isNew: newHome.isNew)
        for place in places {
            handoverWork[room]?.place = place.name
            let people = try await people(of: place, in: old, handover)
            let next = try await following(place, people)
            _ = try await align(next.room, with: people, for: room, asks: true, isNew: next.isNew)
            if handover.moved[place.room] == nil { try await post(.moved(id, from: place.room, to: next.room), in: room) }
            if place.channel != nil { handoverWork[room]?.moved += 1 }
        }
        handoverWork[room]?.place = nil
        if handover.moved[room] == nil { try await post(.moved(id, from: room, to: newHome.room), in: room) }

        try await post(.copying(id), in: room)
        try? await Task.sleep(for: copyDelay)
        try await copyAndFinish(home, heir: own, made: made)
    }

    /// Copies until a whole look at the old rooms finds nothing new, so what an older app wrote meanwhile comes too.
    private func copyAndFinish(_ home: HandoverPlace, heir: String, made: [String: [String]]) async throws {
        var copied: [String: Int] = [:], gone = Set<String>(), details: GroupPost?
        for _ in 0..<5 {
            let (old, handover, id) = try await movingGroup(home.room, heir: heir)
            let places = places(in: old, handover)
            guard let newHome = handover.moved[home.room], places.allSatisfy({ handover.moved[$0.room] != nil }) else { throw HandoverStop.somethingChanged }
            let links = HandoverLinks(rooms: handover.moved, ids: companionIDs(in: old, handover))
            var isSame = true
            handoverWork[home.room]?.place = nil
            let everyone = try await people(of: home, in: old, handover)
            if try await align(newHome, with: everyone, for: home.room, asks: true, isNew: false) { details = nil }
            for place in places {
                guard let next = handover.moved[place.room] else { continue }
                handoverWork[home.room]?.place = place.name
                let people = try await people(of: place, in: old, handover)
                if try await align(next, with: people, for: home.room, asks: true, isNew: false) { copied[place.room] = nil }
                let isChat = place.channel?.kind == .text || place.channel?.kind == .voice
                let history = try await isChat ? nil : rooms.historyForAccessCheck(of: place.room)
                let size = history?.events.count ?? 0
                guard copied[place.room] != size else { continue }
                isSame = false
                // Whatever a try that stopped partway left there would stand in for what's true now.
                try await clear(next, by: heir)
                if try await copy(place, history, from: old, to: next, home: newHome, handover, links) { gone.remove(place.room) }
                else { gone.insert(place.room) }
                copied[place.room] = size
            }
            handoverWork[home.room]?.place = nil
            let now = GroupPost.snapshot(of: newGroup(after: old, handover, without: gone))
            if details != now {
                isSame = false
                try await clear(newHome, by: heir)
                try await rooms.post(now.encoded(), to: newHome)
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
            try await post(.finished(id), in: home.room)
            await tidy(old, handover, made: made)
            return
        }
        throw HandoverStop.somethingChanged
    }

    /// Invitations to the old rooms nobody took up, and rooms made twice, end here. Nothing depends on it.
    private func tidy(_ old: Group, _ handover: GroupHandover, made: [String: [String]]) async {
        for member in old.members where member.isInvited && member.role < .admin {
            for room in Array(handover.moved.keys) { _ = await removeAndCheck(member.username.lowercased(), from: room) }
        }
        for room in Set(made.values.flatMap { $0 }).subtracting(handover.moved.values) { try? await rooms.leave(room) }
    }

    /// After a move is called off, the phone that was making it empties and leaves the rooms it made.
    private func cleanUp(_ old: Group, _ handover: GroupHandover, own: String) async {
        let all = Set([old.room] + (old.channels + old.retired).map(\.room) + (old.docs + old.retiredDocs).map(\.room))
        guard let made = try? await rooms.successors(of: all) else { return }
        for room in made.values.flatMap({ $0 }) {
            if await empty(room, except: own) { try? await rooms.leave(room) }
        }
        handoverWork[old.room] = nil
        leftBehind[old.room] = nil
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
            // On their way to Guest, so they arrive as one.
            return old.roles.lowering.contains(handle) ? GroupMember(username: member.username, role: .guest, isInvited: member.isInvited) : member
        }
    }

    /// Everyone but the new owner who belongs in the room that follows, with their level there.
    private func people(of place: HandoverPlace, in old: Group, _ handover: GroupHandover) async throws -> [String: Int] {
        let roster = roster(after: old, handover)
        var levels: [String: Int] = [:]
        if let doc = place.doc {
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

    private func grants(_ now: GroupDocGrants?, for roster: [GroupMember], _ handover: GroupHandover) -> GroupDocGrants {
        var grants = now ?? GroupDocGrants()
        let people = Set(roster.map { $0.username.lowercased() })
        grants.userGrants = grants.userGrants.filter { people.contains($0.key) && $0.key != handover.heir }
        grants.userGrants[handover.owner] = .edit
        return grants
    }

    /// Makes a new room hold just these people at these levels. Says whether anyone was asked in, because they can't
    /// open what was posted before.
    private func align(_ room: String, with people: [String: Int], for old: String, asks: Bool, isNew: Bool) async throws -> Bool {
        let power = try await rooms.power(of: room)
        let own = await resolvedOwnUsername()?.lowercased()
        let here = Set(power.members.map { $0.username.lowercased() })
        for person in here.subtracting(people.keys) where person != own {
            guard await removeAndRotate(person, from: room) else { throw SharedRoomError.notAllowed }
        }
        let listed = Dictionary(power.rules.users.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: max)
        var change = RoomLevelChange()
        for (person, level) in people where listed[person] != level { change.users[person] = level }
        // A room keeps the level of someone who isn't in it.
        for (person, level) in listed where people[person] == nil && person != own && level != 0 { change.users[person] = 0 }
        if !change.isEmpty { try await rooms.change(change, in: room) }
        guard asks else { return false }
        var asked = false
        for person in people.keys.sorted() where !here.contains(person) && leftBehind[old]?.contains(person) != true {
            // Someone who turned the new room down, or left it, isn't asked again.
            if !isNew, try await rooms.lastMembershipEvent(of: person, in: room) != nil { continue }
            switch try await rooms.bringAlong(person, to: room) {
            case .invited: asked = true
            case .refused: leftBehind[old, default: []].insert(person)
            case .later: throw HandoverStop.invitesLater
            }
        }
        return asked
    }

    // MARK: Copying

    private func clear(_ room: String, by own: String) async throws {
        for case .post(let id, let sender, _, _) in try await rooms.historyForAccessCheck(of: room).events where sender.lowercased() == own {
            try await rooms.redact(id, in: room)
        }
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
        group.roles = old.roles.moved(to: handover.moved, people: Set(old.members.map { $0.username.lowercased() }))
        return group
    }

    /// Posts what the new room is read from: whose it is, then a copy that keeps who wrote what. Chats start empty and
    /// their earlier messages stay where they were. False for a doc that has been closed meanwhile.
    private func copy(_ place: HandoverPlace, _ history: SharedRoomHistory?, from old: Group, to next: String, home: String,
                      _ handover: GroupHandover, _ links: HandoverLinks) async throws -> Bool {
        if let doc = place.doc, let history {
            return try await copyDoc(doc, history, from: old, to: next, home: home, handover, links)
        }
        guard let channel = place.channel else { return true }
        try await rooms.post(GroupPost.binding(to: home, kind: channel.kind).encoded(), to: next)
        guard let history else { return true }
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
        for part in parts { try await rooms.post(part, to: next) }
        return true
    }

    private func copyDoc(_ doc: GroupDoc, _ history: SharedRoomHistory, from old: Group, to next: String, home: String,
                         _ handover: GroupHandover, _ links: HandoverLinks) async throws -> Bool {
        let state = GroupDocRoomState.reading(room: doc.room, history: history, in: old, doc: doc)
        guard state.binding == .bound, !state.isVoided, !state.isClosed else { return false }
        guard let host = doc.docKind.flatMap({ docHosts[$0] }) else { throw SharedRoomError.notAllowed }
        var replay = state.replay
        if doc.docKind?.isCompanion == true {
            guard let database = old.docs.first(where: { editorViewsRoom(for: $0, in: old)?.room == doc.room }) else { return false }
            let views = Self.editorViews(replay, from: try await databaseEditors(of: database, in: old), docID: doc.docID)
            replay = views.kept.isWhole ? views.kept : views.repaired
        } else {
            guard replay.isWhole else { throw SharedRoomError.notAllowed }
        }
        let type = SharedRoomMarker.groupDoc.messageType
        try await rooms.post(GroupPost.docBinding(to: home).encoded(), msgtype: SharedRoomMarker.group.messageType, to: next)
        if doc.restricted {
            let grants = grants(state.grants, for: roster(after: old, handover), handover)
            try await rooms.post(GroupDocGrantsPost(grants: grants).encoded(), msgtype: type, to: next)
        }
        // Views nobody has vouched for start again, as they would on any admin's phone.
        guard replay.isWhole else { return true }
        let payloads = try host.handoverPayloads(room: doc.room, replay: replay)
        guard !payloads.isEmpty else { throw SharedRoomError.notAllowed }
        for payload in payloads { try await rooms.post(links.apply(payload), msgtype: type, to: next) }
        for comment in host.handoverComments(room: doc.room, replay: replay) {
            try await rooms.post(links.apply(GroupDocCopiedComment(comment).encoded()), msgtype: type, to: next)
        }
        return true
    }
}
