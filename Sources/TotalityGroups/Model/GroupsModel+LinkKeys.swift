import Foundation
import TotalityCore

/// So the owner and every admin can copy an invite link, its secret travels in an encrypted doc room of its own that
/// only they are in. The owner's phone makes it, because only a room's maker can always take someone out of it. It is
/// listed by a post older apps skip, so none of them shows it as a channel or a doc. Anything that fails leaves the link
/// only where it was made.
extension GroupsModel {
    /// One link as it travels in the room, and who was there to read it.
    struct SharedLinkKey: Codable, Equatable {
        static let kind = "inviteLinkKey"
        var kind = SharedLinkKey.kind
        let link: StoredCreatedInviteLink
        let to: [String]

        static func read(_ body: String) -> SharedLinkKey? {
            guard let key = try? JSONDecoder().decode(SharedLinkKey.self, from: Data(body.utf8)), key.kind == Self.kind else { return nil }
            return key
        }

        func encoded() throws -> String { String(decoding: try JSONEncoder().encode(self), as: UTF8.self) }
    }

    /// Whether lowering or removing this person ends links they could copy.
    public func endsLinks(losing member: GroupMember, in group: Group) -> Bool {
        member.role == .admin && linksRoom(of: group.room) != nil
    }

    /// As the group lists it, or as made here before the listing has come back.
    private func linksRoom(of room: String) -> String? { group(room)?.linksRoom ?? madeLinksRooms[room] }

    /// The owner and admins by the group room's own levels, joined or invited.
    private func linkHolders(of room: String) async throws -> [String: Int] {
        try await rooms.freshMembers(of: room)
            .filter { $0.level >= GroupRole.manageLevel }
            .reduce(into: [:]) { $0[$1.username.lowercased()] = $1.level }
    }

    /// Makes the room and what's in it match who may copy links now: ends links someone outside could copy and takes
    /// them out, lets new admins in, sends them what this phone holds, and reads what the others sent.
    public func syncLinkKeys(in roomID: String, now: Date = Date()) async {
        guard !closed, !syncingLinkKeys.contains(roomID), let keychain = inviteKeychain, let account = inviteAccountID,
              let group = group(roomID), !stale.contains(roomID), !group.listingIncomplete,
              let own = await resolvedOwnUsername()?.lowercased() else { return }
        syncingLinkKeys.insert(roomID)
        defer { syncingLinkKeys.remove(roomID) }
        guard let holders = try? await linkHolders(of: roomID) else { return }
        guard let ownLevel = holders[own] else {
            sharedInviteLinks[roomID] = nil
            loadInviteLinks(for: group, now: now)
            return
        }
        let isOwner = ownLevel >= GroupRole.owner.rawValue

        var keys = linksRoom(of: roomID)
        if keys == nil {
            guard isOwner, holders.count > 1 else { return }
            let admins = holders.filter { $0.key != own }.mapValues { _ in GroupRole.manageLevel }
            guard let made = try? await rooms.allocate(.doc, inviting: admins), made.arrived,
                  await rooms.isRoomEncrypted(made.id),
                  (try? await rooms.post(GroupPost.linksRoom(made.id).encoded(), to: roomID)) != nil else { return }
            keys = made.id
            madeLinksRooms[roomID] = made.id
        }
        guard let keys else { return }
        if rooms.membership(in: keys) == .invited {
            // Only the owner's room is listed, so only the owner's invitation is taken.
            guard await rooms.inviter(of: keys)?.lowercased() == group.owner?.lowercased(),
                  (try? await rooms.accept(keys)) != nil else { return }
        }
        guard rooms.membership(in: keys) == .joined, let history = try? await rooms.history(of: keys),
              var inside = try? await rooms.channelOccupants(keys) else { return }
        inside = Set(inside.map { $0.lowercased() })

        var links: [String: StoredCreatedInviteLink] = [:]
        var readers: [String: Set<String>] = [:]
        for case .post(_, let sender, _, let body) in history.events {
            guard let key = SharedLinkKey.read(body), key.link.groupRoomId == roomID,
                  key.link.originalURL.flatMap(InviteLink.parse) != nil else { continue }
            let sender = sender.lowercased()
            readers[key.link.id, default: []].formUnion(key.to + [sender])
            if holders[sender] != nil { links[key.link.id] = key.link }
            else if links[key.link.id] == nil { links[key.link.id] = key.link }
        }
        // Whether one is used up or revoked is asked when Invite links opens, never on every pass.
        var ended = Set((sharedInviteLinks[roomID] ?? []).filter { $0.hasEnded == true || $0.revokedAt != nil }.map(\.id))
        ended.formUnion(links.values.filter { $0.expiresAt <= now }.map(\.id))

        let outsiders = inside.subtracting(holders.keys)
        if !outsiders.isEmpty {
            // Their links end first. While one can't be ended, or they can't be taken out, nothing more goes in.
            var allEnded = true
            for (id, link) in links where !ended.contains(id) && !(readers[id] ?? []).isDisjoint(with: outsiders) {
                guard let service = inviteService, (try? await service.revoke(linkId: link.id, groupRoomId: roomID)) != nil else {
                    allEnded = false
                    continue
                }
                keychain.markRevoked(linkId: link.id, account: account)
                ended.insert(id)
                var dead = link
                dead.revokedAt = now
                sharedInviteLinks[roomID] = (sharedInviteLinks[roomID] ?? []).filter { $0.id != id } + [dead]
            }
            var allOut = allEnded
            if allEnded {
                for handle in outsiders where !(await removeAndRotate(handle, from: keys)) { allOut = false }
            }
            guard allOut else {
                notice = "Some invite links couldn’t be ended. Open Invite links to try again."
                publishLinks(links, without: ended, in: group, now: now)
                return
            }
            inside.subtract(outsiders)
        }

        if isOwner {
            var invited = false
            for handle in holders.keys where handle != own && !inside.contains(handle) {
                if (try? await rooms.invite(handle, level: GroupRole.manageLevel, to: keys)) != nil {
                    inside.insert(handle)
                    invited = true
                }
            }
            // Someone who has just joined the group can't read the earlier listing.
            if invited { try? await rooms.post(GroupPost.linksRoom(keys).encoded(), to: roomID) }
        }

        var mine: [String: StoredCreatedInviteLink] = links
        for link in keychain.createdLinks(account: account, groupRoomId: roomID, now: now) where link.shared == true {
            mine[link.id] = link
        }
        for (id, link) in mine where !ended.contains(id) && link.hasEnded != true && link.revokedAt == nil && link.expiresAt > now {
            guard !inside.subtracting([own]).isSubset(of: readers[id] ?? []) || links[id] == nil else { continue }
            // Looked at again right before each one goes in.
            guard !closed, let still = try? await linkHolders(of: roomID),
                  let there = try? await rooms.channelOccupants(keys),
                  Set(there.map { $0.lowercased() }).isSubset(of: still.keys),
                  await rooms.isRoomEncrypted(keys), (try? await rooms.rotateSession(in: keys)) != nil,
                  let body = try? SharedLinkKey(link: link, to: there.map { $0.lowercased() }.sorted()).encoded() else { break }
            guard (try? await rooms.post(body, msgtype: SharedRoomMarker.groupDoc.messageType, to: keys)) != nil else { break }
            links[id] = link
        }
        publishLinks(links, without: ended, in: group, now: now)
    }

    private func publishLinks(_ links: [String: StoredCreatedInviteLink], without ended: Set<String>, in group: Group, now: Date) {
        guard !closed else { return }
        // What was learned about one since it was sent is kept.
        let known = Dictionary((sharedInviteLinks[group.room] ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let sent = links.values.filter { known[$0.id] == nil && !ended.contains($0.id) && $0.expiresAt > now }
        sharedInviteLinks[group.room] = known.values.filter { $0.expiresAt > now } + sent
        loadInviteLinks(for: group, now: now)
    }
}
