import Foundation
import TotalityCore

/// Capacity and invitation-seat rules for Groups (Decision A3, X13).
public enum GroupLimits {
    /// Maximum people in a group, counting joined members and unexpired pending invitations.
    public static let maxMembers = 200
    /// How long a pending invitation holds a seat before expiring and freeing it.
    public static let inviteSeatLifetime: TimeInterval = 7 * 86_400
}

extension GroupsModel {
    private func mergedInviteTimestamps(in room: String) -> [String: Date] {
        let saved = agentStore.inviteTimestamps()[room] ?? [:]
        return saved.merging(inviteTimestamps[room] ?? [:]) { _, mem in mem }
    }

    func recordInviteTimestamp(_ username: String, in room: String, at date: Date) {
        let key = username.lowercased()
        var roomMap = mergedInviteTimestamps(in: room)
        roomMap[key] = date
        inviteTimestamps[room] = roomMap
        var all = agentStore.inviteTimestamps()
        all[room] = roomMap
        agentStore.saveInviteTimestamps(all)
    }

    func clearInviteTimestamp(_ username: String, in room: String) {
        let key = username.lowercased()
        var roomMap = mergedInviteTimestamps(in: room)
        roomMap[key] = nil
        inviteTimestamps[room] = roomMap
        var all = agentStore.inviteTimestamps()
        all[room] = roomMap.isEmpty ? nil : roomMap
        agentStore.saveInviteTimestamps(all)
    }

    /// How long an invitation still holds its seat, or nil when this phone doesn't know when it was sent.
    public func lapses(_ username: String, in room: String, now: Date = Date()) -> String? {
        mergedInviteTimestamps(in: room)[username.lowercased()].map { Self.lapseText(sentAt: $0, now: now) }
    }

    static func lapseText(sentAt: Date, now: Date) -> String {
        let left = sentAt.addingTimeInterval(GroupLimits.inviteSeatLifetime).timeIntervalSince(now)
        guard left > 0 else { return "Lapsed" }
        let days = Int((left / 86_400).rounded(.up))
        return days == 1 ? "Lapses in 1 day" : "Lapses in \(days) days"
    }

    /// People from your other groups who aren't in this one, to pick from without typing.
    public func inviteCandidates(for group: Group) -> [String] {
        var taken = Set(group.members.map { $0.username.lowercased() })
        if let own = ownUsername { taken.insert(own.lowercased()) }
        return groups.filter { $0.room != group.room }.flatMap(\.members)
            .filter { !$0.isInvited && taken.insert($0.username.lowercased()).inserted }
            .map(\.username).sorted()
    }

    func isInviteExpired(_ username: String, in room: String, now: Date = Date()) -> Bool {
        guard let sentAt = mergedInviteTimestamps(in: room)[username.lowercased()] else { return false }
        return now.timeIntervalSince(sentAt) >= GroupLimits.inviteSeatLifetime
    }

    /// When the seat held by an invitation to you goes back to its group.
    public func seatEnds(_ invite: SharedRoomInvite) -> Date? { invite.date?.addingTimeInterval(GroupLimits.inviteSeatLifetime) }

    /// Pending invitations whose 7-day seat hold has expired.
    public func expiredPendingInvites(in group: Group, now: Date = Date()) -> [GroupMember] {
        group.members.filter { $0.isInvited && isInviteExpired($0.username, in: group.room, now: now) }
    }

    /// Seats currently held in `group`: joined members plus unexpired pending invitations.
    public func seatCount(in group: Group, now: Date = Date()) -> Int {
        group.members.filter { member in
            guard member.isInvited else { return true }
            return !isInviteExpired(member.username, in: group.room, now: now)
        }.count
    }
}
