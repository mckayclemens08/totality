import Foundation

/// One kind of alert a module can send, with its own switch on the Notifications page (issue 232).
public struct NotificationKind: Hashable, Codable, Sendable, Identifiable {
    public let module: ModuleID
    /// Short and stable, such as "like". With the module it names the switch, so it never changes.
    public let key: String
    public let name: String
    public let detail: String
    /// On until the person turns it off. Noisy kinds start off.
    public let startsOn: Bool

    public init(module: ModuleID, key: String, name: String, detail: String, startsOn: Bool = true) {
        self.module = module
        self.key = key
        self.name = name
        self.detail = detail
        self.startsOn = startsOn
    }

    public var id: String { module.rawValue + "." + key }
}

/// What a lock-screen button does. A module offers only the ones that make sense for it, and handles
/// them itself.
public enum NotificationAction: String, Codable, Sendable, CaseIterable {
    case reply, markRead, done, snoozeShort, snoozeMorning, approve, decline, snoozeTen, open

    /// The identifier iOS knows the button by.
    public var identifier: String { "totality.action." + rawValue }

    public init?(identifier: String) {
        guard identifier.hasPrefix("totality.action.") else { return nil }
        self.init(rawValue: String(identifier.dropFirst("totality.action.".count)))
    }

    public var title: String {
        switch self {
        case .reply: "Reply"
        case .markRead: "Mark read"
        case .done: "Done"
        case .snoozeShort: "Snooze 15 minutes"
        case .snoozeMorning: "Snooze until 9 AM"
        case .approve: "Approve"
        case .decline: "Decline"
        case .snoozeTen: "Snooze 10 min"
        case .open: "Open"
        }
    }

    /// Whether the button needs the phone unlocked. Replying and approving act for the person, so they do.
    public var needsUnlock: Bool { self == .reply || self == .approve || self == .decline }
}

/// Where tapping an alert goes: a module and one thing in it, such as a chat, a post or a profile. Only
/// the module that made it reads `item`.
public struct NotificationTarget: Hashable, Codable, Sendable {
    public let module: ModuleID
    /// What kind of thing `item` names, such as "post", "profile" or "chat".
    public let kind: String
    public let item: String
    /// The opaque account ID that owned the notification when it was made.
    public let owner: String?
    /// Exact event, message, thread, comment, call, or mailbox IDs (HOME-18, alerts-check.md).
    /// All optional so older payloads continue to decode unchanged.
    public let event: String?
    public let thread: String?
    public let comment: String?
    public let call: String?
    public let mailbox: String?

    public init(
        module: ModuleID, kind: String, item: String, owner: String? = nil,
        event: String? = nil, thread: String? = nil, comment: String? = nil,
        call: String? = nil, mailbox: String? = nil
    ) {
        self.module = module
        self.kind = kind
        self.item = item
        self.owner = owner
        self.event = event
        self.thread = thread
        self.comment = comment
        self.call = call
        self.mailbox = mailbox
    }

    /// Returns a copy carrying `owner` when it isn't already stamped, so saved targets stay bound to their account.
    public func owned(by owner: String?) -> NotificationTarget {
        guard let owner, self.owner == nil else { return self }
        return NotificationTarget(
            module: module, kind: kind, item: item, owner: owner,
            event: event, thread: thread, comment: comment, call: call, mailbox: mailbox
        )
    }

    /// The keys an alert carries it under. Only IDs: never words from the content.
    public var userInfo: [String: String] {
        var info = ["totality.module": module.rawValue, "totality.kind": kind, "totality.item": item]
        info["totality.owner"] = owner
        info["totality.event"] = event
        info["totality.thread"] = thread
        info["totality.comment"] = comment
        info["totality.call"] = call
        info["totality.mailbox"] = mailbox
        return info
    }

    public init?(userInfo: [AnyHashable: Any]) {
        guard let raw = userInfo["totality.module"] as? String, let module = ModuleID(rawValue: raw),
              let kind = userInfo["totality.kind"] as? String, let item = userInfo["totality.item"] as? String
        else { return nil }
        self.init(
            module: module, kind: kind, item: item,
            owner: userInfo["totality.owner"] as? String,
            event: userInfo["totality.event"] as? String,
            thread: userInfo["totality.thread"] as? String,
            comment: userInfo["totality.comment"] as? String,
            call: userInfo["totality.call"] as? String,
            mailbox: userInfo["totality.mailbox"] as? String
        )
    }

    /// Returns a copy bound to `owner` while preserving every exact destination field.
    public func withOwner(_ owner: String) -> NotificationTarget {
        NotificationTarget(
            module: module, kind: kind, item: item, owner: owner,
            event: event, thread: thread, comment: comment, call: call, mailbox: mailbox
        )
    }

    /// Recovers a safe account-bound Messages target from a raw push payload when the notification
    /// service extension timed out or was bypassed (alerts-check.md cause 4).
    /// Requires either a matching random push `registration` UUID (`recipient`) or a matching local
    /// `totality.owner`. Unbound or mismatched pushes are rejected so they never open under the wrong account.
    public static func fromRawPush(
        userInfo: [AnyHashable: Any], owner: String?, registration: UUID? = nil
    ) -> NotificationTarget? {
        guard let owner, !owner.isEmpty,
              let room = userInfo["room_id"] as? String, !room.isEmpty else { return nil }
        let matched: Bool
        if let recipient = userInfo["recipient"] as? String, !recipient.isEmpty {
            if let registration, let pushID = UUID(uuidString: recipient) {
                matched = pushID == registration
            } else {
                matched = recipient == owner
            }
        } else if let payloadOwner = userInfo["totality.owner"] as? String, !payloadOwner.isEmpty {
            matched = payloadOwner == owner
        } else {
            matched = false
        }
        guard matched else { return nil }
        let event = (userInfo["event_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let thread = (userInfo["thread_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return NotificationTarget(
            module: .messages, kind: "chat", item: room,
            owner: owner, event: event, thread: thread
        )
    }
}

/// One alert, written on this phone from what a module fetched. The server never sees it.
/// The word under every alert's title that says which part of Totality it's from (owner, 2026-11-26: a
/// Gmail alert showed only a sender and a subject, and could have been anything).
public enum NotificationWording {
    public static func subtitle(for module: ModuleID) -> String {
        switch module {
        case .mail: "New email"
        case .messages: "Message"
        case .social: "Social"
        case .calendar: "Calendar"
        case .tasks: "Task"
        case .photos: "Photos"
        case .reader: "Reader"
        case .weather: "Weather"
        case .clock: "Clock"
        case .contacts: "Contacts"
        case .hiking: "Hiking"
        case .news: "News"
        case .health: "Health"
        case .groups: "Groups"
        case .web: "Web"
        case .calls: "Call"
        case .money: "Money"
        case .player: "Player"
        case .ai: "Ask Totality"
        }
    }
}

public struct AppNotification: Hashable, Sendable, Identifiable {
    /// Stable for the same event, so the same thing is never alerted twice.
    public let id: String
    public let kind: NotificationKind
    public let title: String
    /// The line under the title that says what this is: "New email · Gmail", "Message". Nil uses the
    /// module's own word, so no alert reaches the lock screen without saying where it's from.
    public let subtitle: String?
    public let body: String
    /// Whether `body` comes from end-to-end encrypted content, which the Previews switch can hide.
    public let isPrivate: Bool
    /// What the alert is about, for grouping by conversation or post: a chat ID, a post ID.
    public let thread: String
    public let target: NotificationTarget
    public let actions: [NotificationAction]
    /// From someone on the person's Close friends list, which can ring through quiet hours.
    public let fromCloseFriend: Bool
    /// Never rings: it goes with another alert that did.
    public let isQuiet: Bool
    public let date: Date
    /// The username of the one person this is about, for their face in Activity.
    public let person: String?

    public init(
        id: String, kind: NotificationKind, title: String, subtitle: String? = nil, body: String, isPrivate: Bool = false,
        thread: String, target: NotificationTarget, actions: [NotificationAction] = [], fromCloseFriend: Bool = false,
        isQuiet: Bool = false, date: Date, person: String? = nil
    ) {
        self.person = person
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.body = body
        self.isPrivate = isPrivate
        self.thread = thread
        self.target = target
        self.actions = actions
        self.fromCloseFriend = fromCloseFriend
        self.isQuiet = isQuiet
        self.date = date
    }
}

/// A module that sends alerts. It plugs into `NotificationHub`, which the app hands each module's adapter,
/// so modules never import each other (non-negotiable 7).
@MainActor
public protocol NotificationSource: AnyObject {
    var module: ModuleID { get }
    var kinds: [NotificationKind] { get }
    /// What's new since the last call, fetched by the module itself. The first call after install only
    /// marks where it is, so a new phone doesn't ring with everything that came before.
    func newNotifications() async -> [AppNotification]
    /// What this module adds to the app icon's badge, such as unread chats.
    func badgeCount() -> Int
    /// Gets ready to show `target`, before the app brings this module up.
    func prepareToOpen(_ target: NotificationTarget)
    /// A lock-screen button. `text` is what was typed for Reply.
    func perform(_ action: NotificationAction, on target: NotificationTarget, text: String?) async
}

public extension NotificationSource {
    func badgeCount() -> Int { 0 }
    func perform(_ action: NotificationAction, on target: NotificationTarget, text: String?) async {}
}

/// Where a source got to: the time of the newest thing it has seen, kept on this device. Nil until the
/// first look, which only sets it.
public struct NotificationCursor: @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String

    /// `owner` is the account the cursor belongs to, so one account's last look never decides what another
    /// is told about. The first account to open after this was added takes over the phone's old cursor.
    public init(_ name: String, owner: String? = nil, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let shared = "notifications.cursor." + name
        guard let owner else {
            key = shared
            return
        }
        key = shared + "." + owner
        if let old = defaults.object(forKey: shared) {
            if defaults.object(forKey: key) == nil { defaults.set(old, forKey: key) }
            defaults.removeObject(forKey: shared)
        }
    }

    public var date: Date? {
        get { defaults.object(forKey: key) as? Date }
        nonmutating set { defaults.set(newValue, forKey: key) }
    }
}
