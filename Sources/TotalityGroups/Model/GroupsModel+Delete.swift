import Foundation
import TotalityCore

/// Deleting a group (mockup "Leave, hand over or delete"). Only the owner can. Everyone else is removed from
/// every room the group has, each removal checked, the group room last, then the owner leaves them all.
/// What people already received stays on their phones ("Saved copies may remain"); nothing new reaches them.
/// A deletion that stops part way names the rooms still holding people and can be tried again.
extension GroupsModel {
    @discardableResult
    public func deleteGroup(_ shown: Group) async -> Bool {
        guard let group = await current(shown) else { return false }
        guard ownRole(in: group) == .owner, let me = ownUsername?.lowercased() else {
            notice = "Only the owner can delete \(group.name)."
            return false
        }
        guard !isWorking else { return false }
        isWorking = true
        defer { isWorking = false; deletionProgress = nil }
        unfinishedGroupDeletions[group.room] = nil
        deletionProgress = 0

        // Every room the group has: a channel or doc this phone couldn't check stops the deletion, so it never
        // says everyone's out while someone might still be reading.
        let rechecked = await recheck(group)
        let recheckedDocs = await recheckDocs(group)
        var stuck = rechecked.unknown.map { "#\($0.name)" } + recheckedDocs.unknown.map { _ in "a doc" }
        // Listed rooms this phone hasn't checked (not joined, or not verified) count too, as in removal.
        let nowBound = Set(rechecked.bound.map(\.room) + recheckedDocs.bound.map(\.room))
        // Rooms an earlier attempt emptied and then left: a retry doesn't need to check them again.
        let done = Set((emptiedForDeletion[group.room] ?? []).filter { rooms.membership(in: $0) == .left })
        let askedAbout = Set(rechecked.unknown.map(\.room) + recheckedDocs.unknown.map(\.room)).union(done)
        stuck += (unchecked(in: group) + uncheckedRetired(in: group))
            .filter { !nowBound.contains($0.room) && !askedAbout.contains($0.room) }.map { "#\($0.name)" }
        stuck += (uncheckedDocsForRemoval(in: group) + uncheckedRetiredDocs(in: group))
            .filter { !nowBound.contains($0.room) && !askedAbout.contains($0.room) }.map { $0.pool ? "doc pool" : "a doc" }
        if group.listingIncomplete || group.hasUnreadable { stuck.append("channels this phone can't read yet") }
        if stale.contains(group.room) { stuck.append("channels added on another phone") }
        if !stuck.isEmpty { return stop(group, stuck) }

        // A checked doc this phone was only invited to is joined, so the people in it can be removed.
        for doc in (group.docs + group.docPool + group.retiredDocs)
        where verified.contains(Self.docPair(group.room, doc)) && rooms.membership(in: doc.room) == .invited {
            try? await rooms.accept(doc.room)
            if rooms.membership(in: doc.room) != .joined { stuck.append(doc.pool ? "doc pool" : "a doc") }
        }
        if !stuck.isEmpty { return stop(group, stuck) }

        // Invite links stop working first, so nobody asks to join while the rooms empty.
        loadInviteLinks(for: group)
        for link in activeInviteLinks[group.room] ?? [] {
            do { try await revokeInviteLink(link, in: group) } catch { stuck.append("an invite link") }
        }
        if !stuck.isEmpty { return stop(group, stuck) }

        // The group's articles come down while there's still an owner to take them down.
        if let page = group.articlesPage, let groupPages {
            do {
                if let status = try await groupPages.status(of: [page])[page], status.isOwner || status.isOfferedToMe {
                    if !status.isOwner { try await groupPages.accept(page) }
                    try await groupPages.turnOff(page)
                }
            } catch GroupPageError.unavailable {
                // This server has no pages, so there's nothing up.
            } catch {
                notice = "\(group.name)’s articles couldn’t be taken down. Try deleting again."
                return false
            }
        }

        var seen = Set<String>()
        var targets: [(room: String, name: String)] = []
        for channel in channels(of: group) + retiredChannels(of: group) + rechecked.bound where seen.insert(channel.room).inserted {
            targets.append((channel.room, "#\(channel.name)"))
        }
        for doc in docs(of: group) + poolDocs(of: group) + retiredDocs(of: group) + recheckedDocs.bound where seen.insert(doc.room).inserted {
            targets.append((doc.room, doc.pool ? "doc pool" : "a doc"))
        }
        let steps = Double(targets.count + 1)
        for (index, target) in targets.enumerated() {
            if !(await empty(target.room, except: me)) { stuck.append(target.name) }
            deletionProgress = Double(index + 1) / steps
        }
        // The group room only once every channel and doc is empty, so a retry still finds them all.
        guard stuck.isEmpty else { return stop(group, stuck) }
        emptiedForDeletion[group.room, default: []].formUnion(targets.map(\.room))
        guard await empty(group.room, except: me) else { return stop(group, [group.name]) }
        deletionProgress = 1

        var notLeft: [String] = []
        for target in targets {
            try? await rooms.leave(target.room)
            if rooms.membership(in: target.room) != .left { notLeft.append(target.name) }
        }
        try? await rooms.leave(group.room)
        if rooms.membership(in: group.room) != .left { notLeft.append(group.name) }
        guard notLeft.isEmpty else {
            unfinishedGroupDeletions[group.room] = notLeft
            notice = "Everyone else is out, but you're still in \(notLeft.formatted(.list(type: .and))). Try deleting again."
            await load()
            return false
        }
        emptiedForDeletion[group.room] = nil
        unfinishedRemovals[group.room] = nil
        unfinishedRoles[group.room] = nil
        activeInviteLinks[group.room] = nil
        await searchStorage?()?.leave(group.room)
        forgetWiki(group)
        forgetCalendars([group.room])
        await updateReminders()
        await load()
        return true
    }

    /// Removes everyone but `me` from a room, invites included, and checks the room afterwards.
    func empty(_ room: String, except me: String) async -> Bool {
        guard let people = try? await rooms.freshMembers(of: room) else { return false }
        var done = true
        for person in people where person.username.lowercased() != me {
            if !(await removeAndCheck(person.username.lowercased(), from: room)) { done = false }
        }
        return done
    }

    private func stop(_ group: Group, _ stuck: [String]) -> Bool {
        unfinishedGroupDeletions[group.room] = stuck
        notice = "People may still be in \(stuck.formatted(.list(type: .and))) and receive new messages there. Try deleting again."
        return false
    }
}
