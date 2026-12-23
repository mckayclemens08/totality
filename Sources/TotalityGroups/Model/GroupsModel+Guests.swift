import Foundation
import TotalityCore

/// Guests (mockup "Guest access and removal"): a Guest reads and posts only in the channels they're added to,
/// one at a time (core design). Admins and the owner choose those channels. Removing a Guest from a channel is
/// checked against the room afterwards, so the screen never says they're out while they might still be reading.
extension GroupsModel {
    /// Channels a Guest can be added to: the group's bound channels, never the admins' wiki.
    public func guestChannelChoices(in group: Group) -> [GroupChannel] {
        channels(of: group).filter { $0.kind != .adminWiki }
    }

    /// The channels a Guest is in or invited to now, read fresh from each room.
    public func guestChannels(of member: GroupMember, in shown: Group) async throws -> Set<String> {
        let handle = member.username.lowercased()
        var inside = Set<String>()
        for channel in guestChannelChoices(in: shown) {
            let people = try await rooms.freshMembers(of: channel.room)
            if people.contains(where: { $0.username.lowercased() == handle }) { inside.insert(channel.room) }
        }
        return inside
    }

    /// What a save of a Guest's channels didn't finish. `stillIn` lists where they may still be reading.
    public struct GuestChannelResult: Equatable, Sendable {
        public var notAdded: [String] = []
        public var stillIn: [String] = []
        public var isDone: Bool { notAdded.isEmpty && stillIn.isEmpty }
    }

    /// Adds a Guest to `allowed` channels and removes them from every other channel, retired ones included.
    /// A channel this phone hasn't checked counts as one they may still be in, so a save never reads as done
    /// while they might still be reading. The channel editor scopes changes to a single bound room.
    /// Returns nil when nothing was tried.
    @discardableResult
    public func setGuestChannels(_ allowed: Set<String>, for shown: GroupMember, in shownGroup: Group, only room: String? = nil) async -> GuestChannelResult? {
        guard let group = await current(shownGroup) else { return nil }
        guard !stale.contains(group.room) else {
            notice = "\(group.name) didn't load just now. Try again in a moment."
            return nil
        }
        guard let member = group.members.first(where: { $0.username.lowercased() == shown.username.lowercased() }),
              member.role == .guest, !member.isInvited else {
            notice = "@\(shown.username) isn't a Guest in \(group.name) any more."
            return nil
        }
        guard let own = ownRole(in: group), own.manages else {
            notice = "Only admins and the owner choose a Guest's channels."
            return nil
        }
        guard !isWorking else { return nil }
        isWorking = true
        defer { isWorking = false }
        let handle = member.username.lowercased()
        var result = GuestChannelResult()
        let choices = guestChannelChoices(in: group).filter { room == nil || $0.room == room }
        if room != nil {
            guard !choices.isEmpty, !group.listingIncomplete else { return nil }
        } else {
            result.stillIn = (unchecked(in: group) + uncheckedRetired(in: group)).map(\.name)
            if group.hasUnreadable { result.stillIn.append("channels this phone can't read yet") }
        }
        for channel in choices where allowed.contains(channel.room) {
            do {
                let present = try await rooms.freshMembers(of: channel.room).contains { $0.username.lowercased() == handle }
                guard !present else { continue }
                try await rooms.invite(member.username, level: GroupRole.guest.rawValue, to: channel.room)
                try await rooms.post(GroupPost.binding(to: group.room, kind: channel.kind).encoded(), to: channel.room)
            } catch {
                result.notAdded.append(channel.name)
            }
        }
        let others = channels(of: group).filter { !allowed.contains($0.room) || $0.kind == .adminWiki } + retiredChannels(of: group)
        for channel in others where room == nil || channel.room == room {
            if await removeAndCheck(handle, from: channel.room) { continue }
            result.stillIn.append(channel.name)
        }
        // If they left or were removed meanwhile, the new channel invites are taken back.
        if let now = try? await rooms.freshMembers(of: group.room),
           !now.contains(where: { $0.username.lowercased() == handle }) {
            for channel in choices { _ = await removeAndCheck(handle, from: channel.room) }
            notice = "@\(handle) isn't in \(group.name) any more."
            await load()
            return nil
        }
        // A channel edit cannot clear warnings for other channels.
        if room != nil { return result }
        var unfinished = unfinishedRemovals[group.room] ?? [:]
        unfinished[handle] = result.stillIn.isEmpty ? nil : result.stillIn
        unfinishedRemovals[group.room] = unfinished.isEmpty ? nil : unfinished
        if !result.notAdded.isEmpty {
            notice = "Couldn't add @\(handle) to " + result.notAdded.map { "#\($0)" }.joined(separator: ", ") + ". Try again."
        }
        return result
    }
}
