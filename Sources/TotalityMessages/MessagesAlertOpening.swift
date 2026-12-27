import Foundation
import TotalityCore

extension MessagesModel: AlertOpening {
    nonisolated public var module: ModuleID { .messages }

    /// Single alert opener for Messages (HOME-18, AlertRouter).
    /// - Selects exact message/thread/call when known.
    /// - If the exact message ID is missing, opens the chat at its first unread (never guesses latest).
    /// - Returns `.notHere` while still syncing, `.gone` only when explicitly removed/left.
    public func open(_ target: NotificationTarget, request: UUID) async -> AlertOpenResult {
        let room = target.item
        guard !room.isEmpty else { return .gone("This message is no longer available.") }
        if removedRooms.contains(room) {
            return .gone("This conversation is no longer available.")
        }
        if target.kind == "request" {
            if messageRequests.contains(where: { $0.id == room || $0.username == room })
                || requests.contains(where: { $0.id == room }) {
                requestedChat = room
                searchTarget = nil
                openAtFirstUnreadChat = nil
                return .opened
            }
            return .notHere
        }
        guard phase == .ready else { return .notHere }
        let known = chats.contains(where: { $0.id == room })
            || managedChats[room] != nil
            || requests.contains(where: { $0.id == room })
        guard known else { return .notHere }

        if let call = target.call, !call.isEmpty {
            searchTarget = (room: room, event: call, thread: nil)
            openAtFirstUnreadChat = nil
            requestedChat = room
            return .opened
        }
        if let event = target.event, !event.isEmpty {
            searchTarget = (room: room, event: event, thread: target.thread)
            openAtFirstUnreadChat = nil
            requestedChat = room
            return .opened
        }
        // Exact message not known: open at first unread, never guess the latest message.
        searchTarget = nil
        openAtFirstUnreadChat = room
        requestedChat = room
        return .opened
    }
}
