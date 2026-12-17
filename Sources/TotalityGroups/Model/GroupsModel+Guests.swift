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

    /// Adds a Guest to `allowed` channels and removes them from the rest. Returns the names of channels where
    /// the change didn't take, so the screen can say where they may still be; empty when every change was checked.
    @discardableResult
    public func setGuestChannels(_ allowed: Set<String>, for shown: GroupMember, in shownGroup: Group) async -> [String]? {
        guard let group = await current(shownGroup) else { return nil }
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
        var missed: [String] = []
        for channel in guestChannelChoices(in: group) {
            do {
                let people = try await rooms.freshMembers(of: channel.room)
                let present = people.contains { $0.username.lowercased() == handle }
                if allowed.contains(channel.room) {
                    guard !present else { continue }
                    try await rooms.invite(member.username, level: GroupRole.guest.rawValue, to: channel.room)
                    try await rooms.post(GroupPost.binding(to: group.room, kind: channel.kind).encoded(), to: channel.room)
                } else if present, !(await removeAndCheck(handle, from: channel.room)) {
                    missed.append(channel.name)
                }
            } catch {
                missed.append(channel.name)
            }
        }
        // If they left or were removed meanwhile, the new channel invites are taken back.
        if let now = try? await rooms.freshMembers(of: group.room),
           !now.contains(where: { $0.username.lowercased() == handle }) {
            for channel in guestChannelChoices(in: group) { _ = await removeAndCheck(handle, from: channel.room) }
            notice = "@\(handle) isn't in \(group.name) any more."
            return nil
        }
        if !missed.isEmpty {
            notice = "Couldn't change @\(handle)'s access to " + missed.map { "#\($0)" }.joined(separator: ", ") + ". Try again."
        }
        return missed
    }
}
