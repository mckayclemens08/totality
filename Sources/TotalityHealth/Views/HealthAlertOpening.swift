import Foundation
import TotalityCore

extension HealthModel: AlertOpening {
    nonisolated public var module: ModuleID { .health }

    /// Single alert opener for Health (HOME-18, AlertRouter).
    /// Routes each dated goal nudge (calories, protein, steps, workout) to its matching screen and day.
    public func open(_ target: NotificationTarget, request: UUID) async -> AlertOpenResult {
        guard ["calories", "protein", "steps", "workout"].contains(target.kind) else {
            return .gone("This Health reminder is no longer available.")
        }
        guard phase == .ready else { return .notHere }
        let date = Double(target.item).map(Date.init(timeIntervalSince1970:))
        requestGoal(target.kind, date: date)
        return .opened
    }
}
