import Foundation
import TotalityCore

extension TasksModel: AlertOpening {
    nonisolated public var module: ModuleID { .tasks }

    /// Single alert opener for Tasks (HOME-18, AlertRouter).
    /// Returns `.opened` only once the task exists in `tasks` and is selected.
    /// Returns `.gone` only when deletion is confirmed.
    public func open(_ target: NotificationTarget, request: UUID) async -> AlertOpenResult {
        guard target.kind == "task", let id = UUID(uuidString: target.item) else {
            return .gone("This task is no longer here.")
        }
        if deletedTaskIDs.contains(id) {
            dismissRequestedTask()
            return .gone("This task was deleted.")
        }
        guard phase == .ready else {
            requestedTask = id
            return .notHere
        }
        if tasks.contains(where: { $0.id == id }) {
            requestedTask = id
            requestedTaskStillArriving = nil
            return .opened
        }
        requestedTask = id
        return .notHere
    }
}
