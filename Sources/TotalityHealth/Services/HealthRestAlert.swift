#if canImport(UserNotifications)
import Foundation
import TotalityCore
import UserNotifications

/// The one alert for the end of a rest between sets: sound and buzz, on a locked phone too. It has a
/// single identifier, so there is never more than one.
public enum HealthRestAlert {
    public static let id = "health.rest"

    /// Plans the alert for `ends`, replacing any before it; nil takes it back. True when it will ring.
    @MainActor
    @discardableResult
    public static func set(
        _ ends: Date?, now: Date = Date(),
        backend: any NotificationCenterBackend = DefaultNotificationCenterBackend.shared,
        hub: NotificationHub = .shared,
        ask: (@MainActor () async -> Void)? = nil
    ) async -> Bool {
        backend.removePending(identifiers: [id])
        guard let ends, ends > now, let owner = hub.owner, hub.preferences.isOn(.health) else { return false }
        let session = hub.accountRevision
        if let ask { await ask() } else { await hub.askPermission() }
        guard await backend.isAuthorized(), hub.owner == owner, hub.accountRevision == session else { return false }
        // The person set this timer, so it rings through Focus and quiet hours.
        let request = AlertRequest.request(
            id: id, title: "Rest is over", from: NotificationWording.subtitle(for: .health), body: "Next set", thread: id,
            target: NotificationTarget(module: .health, kind: "rest", item: "", owner: owner),
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: max(1, ends.timeIntervalSince(now)), repeats: false),
            session: session
        )
        do {
            try await backend.add(request)
        } catch {
            return false
        }
        return true
    }
}
#endif
