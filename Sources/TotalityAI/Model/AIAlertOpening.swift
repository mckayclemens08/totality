import Foundation
import TotalityCore

extension AIModel: AlertOpening {
    nonisolated public var module: ModuleID { .ai }

    /// Single alert opener for Ask Totality (HOME-18, AlertRouter).
    /// Never publishes `requestedReminder` on `.notHere` so Close cancels cleanly.
    public func open(_ target: NotificationTarget, request: UUID) async -> AlertOpenResult {
        guard target.kind == "schedule", target.item.hasPrefix(AIReminderPlanner.prefix) else {
            return .gone("This reminder is no longer here.")
        }
        let followUpPrefix = AIReminderPlanner.prefix + "followup."
        if target.item.hasPrefix(followUpPrefix),
           let id = UUID(uuidString: String(target.item.dropFirst(followUpPrefix.count))) {
            if schedules.followUps.contains(where: { $0.id == id }) {
                requestedReminder = target.item
                return .opened
            }
            return phase == .ready ? .gone("This follow-up was removed.") : .notHere
        }
        if needsReview.contains(where: { $0.proposal?.metadata["occurrence"] == target.item }) {
            requestedReminder = target.item
            return .opened
        }
        guard phase == .ready else { return .notHere }
        await checkSchedules()
        if needsReview.contains(where: { $0.proposal?.metadata["occurrence"] == target.item }) {
            requestedReminder = target.item
            return .opened
        }
        return .notHere
    }
}
