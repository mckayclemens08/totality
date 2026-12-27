import Foundation
import TotalityCore

extension GroupsModel: AlertOpening {
    nonisolated public var module: ModuleID { .groups }

    /// Single alert opener for Groups (HOME-18, AlertRouter).
    /// Handles invitations, groups, docs, channels (carrying event IDs), and group calendar reminders.
    public func open(_ target: NotificationTarget, request: UUID) async -> AlertOpenResult {
        let asked = target.item
        guard !asked.isEmpty else { return .gone("This group is no longer available.") }
        let room = latestRoom(asked)

        if target.kind == "invite", let invite = invites.first(where: { $0.room == room || $0.room == asked }) {
            answeringInvites = true
            _ = invite
            return .opened
        }
        if let group = groups.first(where: { $0.room == room || $0.docs.contains { $0.room == room } }) {
            if let doc = group.docs.first(where: { $0.room == room }),
               let link = GroupDocLink(group: group.room, doc: doc.room) {
                Task { _ = await openDocLink(link.url) }
            }
            return .opened
        }
        for group in groups {
            if let channel = channels(of: group).first(where: { $0.room == room }) {
                if channel.kind == .text {
                    openChannel?(room, "#\(channel.name)")
                }
                return .opened
            }
        }
        if invites.contains(where: { $0.room == room || $0.room == asked }) {
            answeringInvites = true
            return .opened
        }
        return .notHere
    }
}
