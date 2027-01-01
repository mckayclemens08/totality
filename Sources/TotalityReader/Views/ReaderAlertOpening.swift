import Foundation
import TotalityCore

extension ReaderModel: AlertOpening {
    nonisolated public var module: ModuleID { .reader }

    /// Single alert opener for Reader (HOME-18, AlertRouter).
    /// Handles library items, Drive shelf entries, and shared doc rooms.
    /// Never publishes `requestedItem` on `.notHere` so closing cancels cleanly.
    public func open(_ target: NotificationTarget, request: UUID) async -> AlertOpenResult {
        if target.kind == "sharedDoc" || target.kind == "room" {
            let room = target.item
            guard !room.isEmpty else { return .gone("This shared document is no longer available.") }
            if let shared, shared.docs.contains(where: { $0.room == room }) {
                shared.requestedLinkedRoom = room
                return .opened
            }
            return .notHere
        }
        guard target.kind == "item", let id = UUID(uuidString: target.item) else {
            return .gone("This document is no longer here.")
        }
        if deletedItemIDs.contains(id) {
            return .gone("This document was moved to Recently Deleted.")
        }
        guard phase == .ready else { return .notHere }
        if library.items.contains(where: { $0.id == id }) || library.folders.contains(where: { $0.id == id }) {
            requestedItem = id
            return .opened
        }
        if let route = await openDriveShelfEntry(id), route != nil {
            requestedItem = id
            return .opened
        }
        return .notHere
    }
}
