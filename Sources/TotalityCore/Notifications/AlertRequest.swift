#if canImport(UserNotifications)
import Foundation
import UserNotifications

/// Every alert Totality schedules or posts by itself is made here, so quiet hours, Focus, the name of the part
/// it's from and where a tap goes work the same for all of them.
public enum AlertRequest {
    /// `at` is when it shows, and nil is now. `quiet` is quiet hours: it arrives with no sound. One the person
    /// set a time for, or that can't wait, `comesThroughFocus`.
    public static func make(
        id: String, title: String, from subtitle: String, body: String, thread: String, target: NotificationTarget?,
        category: String = PlannedAlert.category(for: []), at date: Date?, quiet: Bool = false, comesThroughFocus: Bool = true,
        sound: UNNotificationSound = .default, session: UUID? = nil, extra: [String: String] = [:]
    ) -> UNNotificationRequest {
        request(
            id: id, title: title, from: subtitle, body: body, thread: thread, target: target, category: category,
            trigger: date.map {
                UNCalendarNotificationTrigger(
                    dateMatching: Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: $0), repeats: false
                )
            },
            quiet: quiet, comesThroughFocus: comesThroughFocus, sound: sound, session: session, extra: extra
        )
    }

    /// The same, with a trigger of its own: an alarm that repeats, or a countdown.
    public static func request(
        id: String, title: String, from subtitle: String, body: String, thread: String, target: NotificationTarget?,
        category: String = PlannedAlert.category(for: []), trigger: UNNotificationTrigger?, quiet: Bool = false,
        comesThroughFocus: Bool = true, sound: UNNotificationSound = .default, session: UUID? = nil, extra: [String: String] = [:]
    ) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = title
        content.subtitle = subtitle
        content.body = body
        content.threadIdentifier = thread
        content.categoryIdentifier = category
        var info = target?.userInfo ?? [:]
        info[DefaultNotificationCenterBackend.sessionUserInfoKey] = session?.uuidString
        content.userInfo = info.merging(extra) { _, new in new }
        if quiet {
            content.interruptionLevel = .passive
        } else {
            content.sound = sound
            content.interruptionLevel = comesThroughFocus ? .timeSensitive : .active
        }
        return UNNotificationRequest(identifier: id, content: content, trigger: trigger)
    }
}
#endif
