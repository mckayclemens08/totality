import Foundation
import TotalityCore

extension ClockModel: AlertOpening {
    nonisolated public var module: ModuleID { .clock }

    /// Single alert opener for Clock (HOME-18, AlertRouter).
    /// Never publishes `requestedRow` / `requestedSection` on `.notHere` so Close cancels cleanly.
    public func open(_ target: NotificationTarget, request: UUID) async -> AlertOpenResult {
        guard phase == .ready else { return .notHere }
        switch target.kind {
        case "bedtime", "focus":
            requestRow(target.kind + ":" + target.item)
            return .opened
        case "alarm":
            guard let id = UUID(uuidString: target.item) else {
                return .gone("This alarm is no longer set.")
            }
            if alarms.contains(where: { $0.id == id }) {
                requestRow("alarm:\(id.uuidString)")
                return .opened
            }
            return .gone("This alarm was deleted.")
        case "timer":
            guard let id = UUID(uuidString: target.item) else {
                return .gone("This timer has ended.")
            }
            if timers.contains(where: { $0.id == id }) || recentlyFinishedTimer(id, at: now) != nil {
                requestRow("timer:\(id.uuidString)")
                return .opened
            }
            return .gone("This timer has ended.")
        default:
            return .gone("This item is no longer available.")
        }
    }
}
