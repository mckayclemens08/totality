import Foundation
import TotalityCore
import UserNotifications

/// Messages' part of the notifications system (issue 232). The homeserver wakes the phone through
/// `server/push` with nothing but "look again"; this reads the chats on the phone, where the messages are
/// decrypted, and writes the alert. Reply and Mark read work from the lock screen.
@MainActor
public final class MessagesNotifications: NotificationSource {
    nonisolated public static let message = NotificationKind(module: .messages, key: "message", name: "New messages", detail: "")
    nonisolated public static let request = NotificationKind(module: .messages, key: "request", name: "Message requests", detail: "")
    /// A message that @mentions you. Its own switch, so a busy group can be quiet but still reach you.
    nonisolated public static let mention = NotificationKind(module: .messages, key: "mention", name: "Mentions", detail: "Needs New messages on")

    /// How long a wake waits for the first sync to bring the newest messages in.
    static let settle: Duration = .seconds(10)

    public let module = ModuleID.messages
    public let kinds = [message, mention, request]

    private let model: MessagesModel
    private let cursor: NotificationCursor
    /// Unread mentions per chat, and the requests waiting, as of the last look. Kept with the cursor.
    private let mentionsKey: String
    private let requestsKey: String
    private let defaults: UserDefaults
    private let clock: @Sendable () -> Date
    private let expectedAccount: String?

    public init(
        model: MessagesModel, defaults: UserDefaults = .standard,
        clock: @escaping @Sendable () -> Date = Date.init, expectedAccount: String? = nil
    ) {
        self.model = model
        self.expectedAccount = expectedAccount
        self.defaults = defaults
        cursor = NotificationCursor("messages", owner: expectedAccount, defaults: defaults)
        mentionsKey = "notifications.mentions." + (expectedAccount ?? "")
        requestsKey = "notifications.requests." + (expectedAccount ?? "")
        self.clock = clock
    }

    /// Initializes the notification cursor on foreground startup so the first background push doesn't
    /// get dropped setting the baseline.
    public func primeCursorIfNeeded() {
        if cursor.date == nil { cursor.date = clock() }
    }

    public func newNotifications() async -> [AppNotification] {
        guard let since = cursor.date else {
            cursor.date = clock()
            return []
        }
        if model.phase != .ready { await model.connect() } else { await model.wakeSync() }
        guard model.phase == .ready, expectedAccount == nil || model.connectedService?.account == expectedAccount else { return [] }
        // The sync that just started may take a moment to bring in what woke the phone.
        let deadline = ContinuousClock.now + Self.settle
        let knownRequests = defaults.stringArray(forKey: requestsKey).map(Set.init)
        while Self.newest(model.chats + model.requests) <= since, ContinuousClock.now < deadline,
              model.requests.allSatisfy({ knownRequests?.contains($0.id) ?? true }) {
            try? await Task.sleep(for: .milliseconds(300))
        }
        guard expectedAccount == nil || model.connectedService?.account == expectedAccount else { return [] }
        let own = model.connectedService.flatMap { MessagesPeople.handle(of: $0.userID) }
        // An invite carries no time, so a request is new when it wasn't here at the last look.
        let requests = model.requests.filter { knownRequests?.contains($0.id) == false }
        let notes = Self.notes(chats: model.chats, requests: requests, since: since, muted: model.mutedChats,
                               mutedByGroup: model.chatsMutedByGroup, ownHandle: own,
                               mentionsOn: NotificationHub.shared.preferences.isOn(Self.mention)
                                   && NotificationHub.shared.preferences.isOn(Self.message),
                               mentionsBefore: defaults.dictionary(forKey: mentionsKey) as? [String: Int] ?? [:], now: clock())
        defaults.set(Dictionary(model.chats.filter { $0.mentions > 0 }.map { ($0.id, $0.mentions) }, uniquingKeysWith: max), forKey: mentionsKey)
        defaults.set(model.requests.map(\.id), forKey: requestsKey)
        cursor.date = max(since, Self.newest(model.chats + model.requests))
        return notes
    }

    static func newest(_ chats: [ChatSummary]) -> Date {
        chats.compactMap(\.lastActivity).max() ?? .distantPast
    }

    /// One alert per chat with something unread from someone else since `since`, and one per new request.
    /// Decision B5: a direct @mention breaks through a muted channel, never through "Mute everything", which
    /// is a group's own switch. A mention counts even when someone has written since.
    static func notes(
        chats: [ChatSummary], requests: [ChatSummary], since: Date, muted: Set<String> = [],
        mutedByGroup: Set<String> = [], ownHandle: String? = nil, mentionsOn: Bool = true,
        mentionsBefore: [String: Int] = [:], now: Date = Date()
    ) -> [AppNotification] {
        var notes: [AppNotification] = []
        for chat in chats {
            guard chat.unread > 0, let sender = chat.lastSender, let at = chat.lastActivity, at > since else { continue }
            // Check mention before mute so a direct @mention breaks through a muted channel (never Mute everything).
            let lastMentions = mentionsOn && (ownHandle.map { MentionText.mentions($0, in: chat.lastMessage ?? "") } ?? false)
            let mentioned = lastMentions || (mentionsOn && chat.mentions > mentionsBefore[chat.id] ?? 0)
            guard NotificationPolicy.shouldDeliver(
                isMutedChannel: muted.contains(chat.id), isMuteEverything: mutedByGroup.contains(chat.id), isDirectMention: mentioned
            ) else { continue }
            let who = MessagesUsername.display(sender)
            let eventID = (mentioned && !lastMentions) ? (chat.mentionEventID ?? chat.lastEventID) : chat.lastEventID
            let target = NotificationTarget(module: .messages, kind: "chat", item: chat.id, event: eventID, thread: chat.lastThreadID)
            if mentioned, !lastMentions {
                // The mention is further up, so the alert doesn't put the newest message's words to it.
                notes.append(AppNotification(
                    id: "messages.\(chat.id).\(Int(at.timeIntervalSince1970 * 1000))", kind: mention,
                    title: chat.isGroup ? "You were mentioned in \(chat.title)" : "\(chat.title) mentioned you",
                    body: chat.unread == 1 ? "New message" : "\(chat.unread) new messages",
                    thread: chat.id, target: target, actions: [.reply, .markRead], date: at
                ))
                continue
            }
            notes.append(AppNotification(
                id: "messages.\(chat.id).\(Int(at.timeIntervalSince1970 * 1000))", kind: mentioned ? mention : message,
                title: mentioned ? (chat.isGroup ? "\(who) mentioned you in \(chat.title)" : "\(chat.title) mentioned you")
                    : chat.isGroup ? "\(who) in \(chat.title)" : chat.title,
                body: chat.lastLine.map { MentionText.plain($0) } ?? "New message",
                isPrivate: true, thread: chat.id, target: target, actions: [.reply, .markRead], date: at
            ))
        }
        for chat in requests {
            let at = chat.lastActivity ?? now
            guard at > since else { continue }
            let who = chat.from.map(MessagesUsername.display) ?? chat.title
            notes.append(AppNotification(
                id: "messages.request.\(chat.id)", kind: request, title: "Message request from \(who)",
                body: "Open Messages to accept or decline.", thread: chat.id,
                target: NotificationTarget(module: .messages, kind: "request", item: chat.id), date: at
            ))
        }
        return notes
    }

    /// Unread chats, not counting muted ones. Alerts for chats that have since been read, here or on
    /// another device, leave the lock screen as the badge is worked out.
    public func badgeCount() -> Int {
        let muted = model.mutedChats
        let read = Set(model.chats.filter { $0.unread == 0 }.map(\.id))
        if !read.isEmpty { Task { await Self.clearDelivered(readChats: read) } }
        return model.chats.filter { !muted.contains($0.id) }.reduce(0) { $0 + $1.unread }
    }

    /// The chat a delivered alert belongs to: its identifier is `totality.messages.<chat>.<milliseconds>`.
    nonisolated static func chat(ofAlert identifier: String) -> String? {
        let prefix = "totality.messages."
        guard identifier.hasPrefix(prefix), !identifier.hasPrefix(prefix + "request."),
              let dot = identifier.lastIndex(of: "."), dot > identifier.index(identifier.startIndex, offsetBy: prefix.count),
              Int(identifier[identifier.index(after: dot)...]) != nil else { return nil }
        return String(identifier[identifier.index(identifier.startIndex, offsetBy: prefix.count)..<dot])
    }

    /// The chat of an alert that came as a push: the extension's words carry the target, and its plain
    /// "New message" carries the room ID.
    nonisolated static func chat(ofPush info: [AnyHashable: Any]) -> String? {
        if let target = NotificationTarget(userInfo: info), target.module == .messages, target.kind == "chat" {
            return target.item
        }
        return info["room_id"] as? String
    }

    /// Takes down the quiet "Voice call" alerts a chat's calls came with. The missed-call alert the app posts
    /// stays: its identifier is the app's own.
    public nonisolated static func clearCallAlerts(room: String) async {
        let center = UNUserNotificationCenter.current()
        let stale = await center.deliveredNotifications().map(\.request).filter {
            isCallAlert($0.content.userInfo, room: room) && !$0.identifier.hasPrefix("totality.")
        }.map(\.identifier)
        if !stale.isEmpty { center.removeDeliveredNotifications(withIdentifiers: stale) }
    }

    /// Takes down every alert a room left on the screen, once this person is out of it.
    public nonisolated static func clearAlerts(room: String) async {
        await clearDelivered(readChats: [room])
        await clearCallAlerts(room: room)
    }

    nonisolated static func isCallAlert(_ info: [AnyHashable: Any], room: String) -> Bool {
        guard let target = NotificationTarget(userInfo: info) else { return false }
        return target.module == .messages && target.kind == "call" && target.item == room
    }

    private nonisolated static func clearDelivered(readChats: Set<String>) async {
        let center = UNUserNotificationCenter.current()
        let stale = await center.deliveredNotifications().map(\.request).filter {
            let chat = chat(ofAlert: $0.identifier) ?? chat(ofPush: $0.content.userInfo)
            return chat.map(readChats.contains) ?? false
        }.map(\.identifier)
        if !stale.isEmpty { center.removeDeliveredNotifications(withIdentifiers: stale) }
    }

    public func prepareToOpen(_ target: NotificationTarget) {
        guard target.kind == "chat" || target.kind == "call", !target.item.isEmpty else { return }
        if let event = target.event, !event.isEmpty {
            model.searchTarget = (room: target.item, event: event, thread: target.thread)
        } else if target.kind == "call", let call = target.call, !call.isEmpty {
            model.searchTarget = (room: target.item, event: call, thread: target.thread)
        }
        model.requestedChat = target.item
    }

    public func perform(_ action: NotificationAction, on target: NotificationTarget, text: String?) async {
        guard target.kind == "chat", action == .reply || action == .markRead,
              let owner = target.owner, NotificationHub.shared.owner == owner else { return }
        if model.phase != .ready { await model.connect() }
        guard NotificationHub.shared.owner == owner, let service = model.connectedService, service.account == owner,
              let channel = try? await service.openChat(target.item) else { return }
        defer { channel.close() }
        guard NotificationHub.shared.owner == owner else { return }
        if action == .reply, let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            // Sent the same way as from the chat, so it's encrypted on the phone like any message.
            try? await channel.send(text, replyingTo: nil)
        }
        await channel.markRead(share: MessagesPreferences.shareReadAndTyping(defaults, user: service.userID))
    }
}
