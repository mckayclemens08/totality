import Foundation
import TotalityCore

extension MessagesModel: AlertOpening {
    nonisolated public var module: ModuleID { .messages }

    /// Single alert opener for Messages (HOME-18, AlertRouter).
    /// - When `target.event` or `target.call` is present, stays `.notHere` until that exact item exists
    ///   in the loaded chat timeline or chat summary (never finishing before the message arrives).
    /// - If the exact message ID is missing, opens the chat at its first unread (never guesses latest).
    /// - Returns `.gone` only when explicitly removed/left.
    public func open(_ target: NotificationTarget, request: UUID) async -> AlertOpenResult {
        let room = target.item
        guard !room.isEmpty else { return .gone("This message is no longer available.") }
        if removedRooms.contains(room) {
            return .gone("This conversation is no longer available.")
        }
        if target.kind == "request"
            || messageRequests.contains(where: { $0.id == room || $0.username == room })
            || requests.contains(where: { $0.id == room }) {
            if messageRequests.contains(where: { $0.id == room || $0.username == room })
                || requests.contains(where: { $0.id == room }) {
                requestedRequestID = room
                requestedChat = nil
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
            if callHistoryLookup?(call) == true, let openCallHistory {
                requestedChat = nil
                searchTarget = nil
                openAtFirstUnreadChat = nil
                openCallHistory(call)
                return .opened
            }
            guard hasLoadedEvent(room: room, event: call) else { return .notHere }
            searchTarget = (room: room, event: call, thread: nil)
            openAtFirstUnreadChat = nil
            requestedChat = room
            return .opened
        }
        if let event = target.event, !event.isEmpty {
            guard hasLoadedEvent(room: room, event: event) else { return .notHere }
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
