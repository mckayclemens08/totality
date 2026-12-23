import Foundation

/// The Messages alerts this phone's notification extension has already shown, so the app doesn't post them
/// again. Not every message comes with one: over the push service's limit, or before the homeserver has this
/// phone, the push only wakes the app, which then has to post the alert itself. Room IDs and times only.
public struct PushShownAlerts: @unchecked Sendable {
    public static var shared: PushShownAlerts { PushShownAlerts(defaults: SharedContainer.defaults) }
    static let key = "push.shown"
    static let most = 200
    /// The timeline's time for a message and the push's can differ by a moment.
    static let slack: TimeInterval = 1

    private let defaults: UserDefaults

    public init(defaults: UserDefaults) { self.defaults = defaults }

    private var latest: [String: Double] {
        get { defaults.dictionary(forKey: Self.key) as? [String: Double] ?? [:] }
        nonmutating set { defaults.set(newValue, forKey: Self.key) }
    }

    /// An alert for something that happened in `room` at `date` was shown.
    public func record(room: String, date: Date) {
        var all = latest
        let time = date.timeIntervalSince1970
        guard time > all[room] ?? 0 else { return }
        all[room] = time
        if all.count > Self.most {
            all = Dictionary(uniqueKeysWithValues: all.sorted { $0.value > $1.value }.prefix(Self.most).map { ($0.key, $0.value) })
        }
        latest = all
    }

    public func covers(room: String, date: Date) -> Bool {
        guard let shown = latest[room] else { return false }
        return date.timeIntervalSince1970 <= shown + Self.slack
    }

    /// Whether any alert for `room` was shown, for a request, which has no time of its own.
    public func covers(room: String) -> Bool { latest[room] != nil }

    public func clear() { defaults.removeObject(forKey: Self.key) }
}
