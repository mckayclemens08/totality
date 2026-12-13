import Foundation
import TotalityCore

/// Tells the person about a new severe alert for one of their places. It's a notification made on the
/// iPhone itself when Weather refreshes, so no server learns where the person or their places are.
public protocol WeatherAlertNotifying: Sendable {
    /// Asks the system once, when the person turns alerts on. True if they may show.
    func requestPermission() async -> Bool
    /// `quiet` posts it without a sound, for an advisory during quiet hours.
    func notify(title: String, body: String, target: NotificationTarget, quiet: Bool) async
}

/// Which weather alerts the Notifications page lets through, and whether quiet hours are on now.
public struct WeatherAlertChoices: Sendable, Equatable {
    public var warnings: Bool
    public var advisories: Bool
    public var quietNow: Bool

    public init(warnings: Bool, advisories: Bool, quietNow: Bool) {
        self.warnings = warnings
        self.advisories = advisories
        self.quietNow = quietNow
    }
}

/// Which alerts have been announced already, kept as short hashes so the list says nothing about any place.
public struct AnnouncedAlerts: Sendable {
    public static let defaultsKey = "weather.announcedAlerts"
    /// Severe and extreme alerts are warnings; moderate ones are advisories and watches. Minor ones only
    /// show in the app.
    public static let threshold = WeatherAlert.Severity.severe

    /// Whether the person's choices let this alert ring at all.
    public static func allowed(_ alert: WeatherAlert, by choices: WeatherAlertChoices) -> Bool {
        if alert.severity >= threshold { return choices.warnings }
        return alert.severity == .moderate && choices.advisories
    }

    /// Advisories wait for quiet hours to end, so during them they arrive silently. Warnings ring.
    public static func isQuiet(_ alert: WeatherAlert, by choices: WeatherAlertChoices) -> Bool {
        choices.quietNow && alert.severity < threshold
    }

    /// The alerts to announce now: let through by the person's choices, not over, and not announced before.
    public static func toAnnounce(
        _ alerts: [(place: String, alert: WeatherAlert)], seen: Set<String>, at date: Date,
        choices: WeatherAlertChoices = WeatherAlertChoices(warnings: true, advisories: false, quietNow: false)
    ) -> [(place: String, alert: WeatherAlert)] {
        var picked = Set<String>()
        return alerts.filter { item in
            let mark = Self.mark(item.alert.id)
            guard allowed(item.alert, by: choices), (item.alert.ends ?? .distantFuture) > date,
                  !seen.contains(mark), picked.insert(mark).inserted else { return false }
            return true
        }
    }

    static func target(place: String, alertID: String) -> NotificationTarget {
        NotificationTarget(module: .weather, kind: "alert", item: place + ":" + mark(alertID))
    }

    /// A short hash of an alert's ID: the same alert always gives the same mark.
    public static func mark(_ id: String) -> String {
        // FNV-1a, 64 bits. Enough to tell alerts apart; it isn't a secret.
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in id.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return String(hash, radix: 16)
    }
}

#if canImport(UserNotifications)
import UserNotifications

public struct SystemWeatherAlertNotices: WeatherAlertNotifying {
    private let owner: String?

    public init(owner: String? = nil) { self.owner = owner }

    public func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    public func notify(title: String, body: String, target: NotificationTarget, quiet: Bool) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if quiet {
            content.interruptionLevel = .passive
        } else {
            content.sound = .default
            content.interruptionLevel = .timeSensitive
        }
        content.threadIdentifier = "weather-alerts"
        content.categoryIdentifier = PlannedAlert.category(for: [])
        var userInfo = target.userInfo
        userInfo["totality.owner"] = owner
        content.userInfo = userInfo
        let request = UNNotificationRequest(identifier: "weather-alert-\(target.item)", content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }
}
#endif
