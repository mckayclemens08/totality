import Foundation
import TotalityCore

extension WeatherModel: AlertOpening {
    nonisolated public var module: ModuleID { .weather }

    /// Single alert opener for Weather (HOME-18, AlertRouter).
    /// Never publishes `requestedAlert` on `.notHere` so Close cancels cleanly.
    public func open(_ target: NotificationTarget, request: UUID) async -> AlertOpenResult {
        guard target.kind == "alert", !target.item.isEmpty else {
            return .gone("This weather alert has ended.")
        }
        let parts = target.item.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else {
            return .gone("This weather alert has ended.")
        }
        let placeKey = parts[0]
        let alertMark = parts[1]
        guard phase == .ready, let cached = forecasts[placeKey] else {
            return .notHere
        }
        guard shown.contains(where: { $0.key == placeKey }) else {
            return .gone("This place is no longer saved.")
        }
        if alertMark == AnnouncedAlerts.mark(AnnouncedAlerts.rainID) {
            selected = placeKey
            return .opened
        }
        if cached.forecast.activeAlerts(at: now()).contains(where: { AnnouncedAlerts.mark($0.id) == alertMark }) {
            requestedAlert = target.item
            selected = placeKey
            return .opened
        }
        if now().timeIntervalSince(cached.forecast.fetchedAt) < 3600 {
            return .gone("This weather alert has ended.")
        }
        return .notHere
    }
}
