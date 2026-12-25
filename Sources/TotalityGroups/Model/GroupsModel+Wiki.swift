import Foundation
import TotalityCore

extension GroupsModel {
    func forgetWiki(_ group: Group) {
        for channel in group.channels + group.retired where channel.kind == .wiki || channel.kind == .adminWiki {
            wikis[channel.room] = nil
            wikiFailures.remove(channel.room)
        }
    }

    func readWiki(_ channel: GroupChannel, in group: Group) async throws -> Wiki {
        let restricted = channel.kind == .adminWiki
        guard !closed, restricted || channel.kind == .wiki, channels(of: group).contains(channel),
              let role = ownRole(in: group), role >= .member, !restricted || role.manages else {
            throw SharedRoomError.notAllowed
        }
        let history = try await rooms.history(of: channel.room)
        guard history.isEncrypted else { throw SharedRoomError.notEncrypted }
        guard !closed, rooms.membership(in: group.room) == .joined,
              rooms.membership(in: channel.room) == .joined else { throw SharedRoomError.notAllowed }
        return Wiki.reading(history, adminsOnly: restricted)
    }

    // Check both rosters before sharing restricted content, including snapshots for new admins.
    private func checkAudience(_ channel: GroupChannel, in group: Group) async throws {
        let members = try await rooms.members(of: group.room)
        let minimum = channel.kind == .adminWiki ? GroupRole.manageLevel : GroupRole.member.rawValue
        let allowed = Set(members.filter { $0.level >= minimum }.map { $0.username.lowercased() })
        guard let ownUsername, allowed.contains(ownUsername.lowercased()) else { throw SharedRoomError.notAllowed }
        if channel.kind == .adminWiki {
            let audience = try await rooms.members(of: channel.room)
            guard audience.allSatisfy({ $0.level >= minimum && allowed.contains($0.username.lowercased()) }) else {
                throw SharedRoomError.failed("Check admins’ access before posting.")
            }
        }
        guard !closed, rooms.membership(in: group.room) == .joined,
              rooms.membership(in: channel.room) == .joined else { throw SharedRoomError.notAllowed }
    }

    func postWikiSnapshot(_ channel: GroupChannel, in group: Group) async throws {
        let wiki = try await readWiki(channel, in: group)
        guard !wiki.hasUnreadable else { throw SharedRoomError.failed("This phone can't read all of the wiki yet.") }
        for chunk in try wiki.snapshots() {
            try await checkAudience(channel, in: group)
            try await rooms.post(chunk, to: channel.room)
        }
    }

    func send(_ post: WikiPost, in shown: Group, channel: GroupChannel, editing: Bool = false) async throws {
        guard let group = group(shown.room), let role = ownRole(in: group),
              post.kind != .contentSnapshot, canPost(in: channel, of: group) else { throw SharedRoomError.notAllowed }
        try checkNotCopying(group)
        try await checkAudience(channel, in: group)
        let wiki = try await readWiki(channel, in: group)
        if post.kind == .page {
            if wiki.removed.contains(post.id) || (editing && (wiki.hasUnreadable || wiki.pages[post.id] == nil)) {
                let message = "This page may have been removed or moved. Your changes weren't sent."
                notice = message
                throw SharedRoomError.failed(message)
            }
        } else {
            guard let page = wiki.pages[post.id], role.manages || page.author == ownUsername,
                  post.kind != .movePage || wiki.canMove(post.id, under: post.parent) else {
                throw SharedRoomError.notAllowed
            }
        }
        try await rooms.post(post.encoded(), to: channel.room)
        if post.kind == .removePage {
            let id = post.id
            await searchStorage?()?.removeItem(id, channel: channel.room, group: group.room)
        }
        await load()
    }

    /// A return trip needs a new identity because the old room keeps its tombstone forever.
    func changeAccess(_ id: UUID, in shown: Group, from source: GroupChannel) async throws {
        guard let group = group(shown.room), ownRole(in: group)?.manages == true,
              let target = channels(of: group).first(where: { $0.kind == (source.kind == .wiki ? .adminWiki : .wiki) })
        else { throw SharedRoomError.notAllowed }
        let current = try await readWiki(source, in: group)
        guard !current.hasUnreadable, let page = current.pages[id] else {
            throw SharedRoomError.failed("The latest page couldn't be opened.")
        }
        _ = try await readWiki(target, in: group)
        var copy = page.post
        copy.id = UUID()
        copy.accessMove = true
        copy.maker = page.author
        try await checkAudience(source, in: group)
        try await checkAudience(target, in: group)
        try await rooms.post(copy.encoded(), to: target.room)
        do {
            let latest = try await readWiki(source, in: group)
            guard !latest.hasUnreadable, latest.pages[id] == page else { throw SharedRoomError.deliveryUnknown }
            try await checkAudience(source, in: group)
            try await rooms.post(WikiPost(kind: .removePage, id: id).encoded(), to: source.room)
            await searchStorage?()?.removeItem(id, channel: source.room, group: group.room)
        } catch {
            await load()
            throw SharedRoomError.failed("The page was copied, but removal of the original couldn't be confirmed.")
        }
        await load()
    }
}
