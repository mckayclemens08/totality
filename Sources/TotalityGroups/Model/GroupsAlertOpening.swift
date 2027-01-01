import Foundation
import TotalityCore

extension GroupsModel: AlertOpening {
    nonisolated public var module: ModuleID { .groups }

    /// Single alert opener for Groups (HOME-18, AlertRouter).
    /// Selects the exact matching invitation, document, channel message, or calendar event —
    /// never silently dropping an event ID or returning `.opened` for only the parent group.
    public func open(_ target: NotificationTarget, request: UUID) async -> AlertOpenResult {
        let asked = target.item
        guard !asked.isEmpty else { return .gone("This group is no longer available.") }
        let room = latestRoom(asked)

        if target.kind == "invite" {
            guard let invite = invites.first(where: { $0.room == room || $0.room == asked }) else {
                return .notHere
            }
            requestedInviteRoom = invite.room
            answeringInvites = true
            return .opened
        }
        if let group = groups.first(where: { $0.room == room }) {
            if let event = target.event, !event.isEmpty {
                let calendar = calendars[group.room]
                if calendar?.cancelled.contains(where: { event == $0.uuidString || event.hasPrefix($0.uuidString + "-") }) == true {
                    return .gone("This event was cancelled.")
                }
                let calItems = calendar?.items.values
                let match = calItems?.first { item in
                    let id = item.id.uuidString
                    return id == event || event.hasPrefix(id + "-")
                }
                guard let match else { return .notHere }
                requestedCalendarEvent = (group: group.room, event: match.id.uuidString)
                return .opened
            }
            return .opened
        }
        if let group = groups.first(where: { $0.docs.contains { $0.room == room } }),
           let doc = group.docs.first(where: { $0.room == room }),
           let link = GroupDocLink(group: group.room, doc: doc.room) {
            guard let openedGroup = await openDocLink(link.url) else {
                return .gone("This document is no longer available.")
            }
            guard !Task.isCancelled, isRequestCurrent?(request) ?? true else { return .notHere }
            _ = openedGroup
            return .opened
        }
        for group in groups {
            if let channel = channels(of: group).first(where: { $0.room == room }) {
                if channel.kind == .text, let channelMessageOpener {
                    let messageTarget = NotificationTarget(
                        module: .messages, kind: "chat", item: room,
                        owner: target.owner, event: target.event, thread: target.thread, call: target.call
                    )
                    let result = await channelMessageOpener(messageTarget, request, "#\(channel.name)")
                    if result == .opened {
                        requestedChannelEvent = target.event.map { (room: room, event: $0) }
                    }
                    return result
                }
                if let event = target.event, !event.isEmpty {
                    requestedChannelEvent = (room: room, event: event)
                }
                if channel.kind == .text {
                    openChannel?(room, "#\(channel.name)")
                }
                return .opened
            }
        }
        if let invite = invites.first(where: { $0.room == room || $0.room == asked }) {
            requestedInviteRoom = invite.room
            answeringInvites = true
            return .opened
        }
        return .notHere
    }
}
