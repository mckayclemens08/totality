import Foundation
import TotalityCore

extension TasksModel: AlertOpening {
    nonisolated public var module: ModuleID { .tasks }

    /// Single alert opener for Tasks (HOME-18, AlertRouter).
    /// Handles both personal tasks (`kind: "task"`) and shared list rooms (`kind: "room"`).
    /// Never publishes `requestedTask` / `requestedSharedRoom` on `.notHere` so closing cancels cleanly.
    public func open(_ target: NotificationTarget, request: UUID) async -> AlertOpenResult {
        if target.kind == "room" {
            let room = target.item
            guard !room.isEmpty else { return .gone("This shared list is no longer available.") }
            if sharedListsLookup?(room) == true {
                requestedSharedRoom = room
                return .opened
            }
            return .notHere
        }
        guard target.kind == "task", let id = UUID(uuidString: target.item) else {
            return .gone("This task is no longer here.")
        }
        if deletedTaskIDs.contains(id) {
            dismissRequestedTask()
            return .gone("This task was deleted.")
        }
        guard phase == .ready else { return .notHere }
        if tasks.contains(where: { $0.id == id }) {
            requestedTask = id
            requestedTaskStillArriving = nil
            return .opened
        }
        return .notHere
    }
}
