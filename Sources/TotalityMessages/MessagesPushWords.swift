import Foundation
import TotalityCore

/// A new message as the notification extension found it, after opening and decrypting it on this phone.
/// The extension turns the SDK's event into this, and `MessagesPushWords` words the alert, so the words
/// can be tested away from the phone.
public enum PushedMessage: Sendable, Equatable {
    case text(String)
    case image(filename: String, caption: String?)
    case video(filename: String, caption: String?)
    case audio
    case file
    case location
    case sticker
    case poll(String)
    /// An open-once status (opened, screenshot, saved), as its JSON body.
    case onceStatus(String)
    case reaction
    case invite
    /// Someone is calling. The other steps of a call never alert.
    case call
    /// Something with nothing to show, or a message that couldn't be opened.
    case unknown
}

public enum MessagesPushWords {
    /// The target of an alert for a group's channel or doc, which the next one replaces.
    public static let partKind = "part"

    /// The alert for one pushed message, worded as the hub words Messages alerts. `sender` is the Matrix
    /// ID; `senderName` the name the room knows them by, if any.
    public static func note(
        _ message: PushedMessage, sender: String, senderName: String?, roomID: String, roomName: String,
        isDirect: Bool, ownUserID: String?, date: Date, asMention: Bool = true, channel: ShareChannel? = nil,
        eventID: String? = nil, threadID: String? = nil
    ) -> AppNotification {
        let who = senderName.flatMap { $0.isEmpty ? nil : $0 } ?? MessagesUsername.display(sender)
        let target = NotificationTarget(module: .messages, kind: "chat", item: roomID, event: eventID, thread: threadID)
        // Being asked into a group brings an invitation for the group and one for each channel and doc. The group's is
        // the one to answer; the rest come with it, so they never ring.
        if message == .invite, [SharedRoomMarker.group, SharedRoomMarker.groupChannel, SharedRoomMarker.groupDoc].contains(where: { $0.name == roomName }),
           let shared = inviteTo(roomName) {
            let isGroup = roomName == SharedRoomMarker.group.name
            return AppNotification(
                id: "messages.request.\(roomID)", kind: MessagesNotifications.request, title: "\(who) \(shared)", subtitle: "",
                body: isGroup ? "Open Totality to accept or decline." : "", thread: "invites",
                target: NotificationTarget(module: .groups, kind: isGroup ? "invite" : partKind, item: roomID), isQuiet: !isGroup, date: date
            )
        }
        if message == .invite, let shared = inviteTo(roomName) {
            return AppNotification(
                id: "messages.request.\(roomID)", kind: MessagesNotifications.request, title: "\(who) \(shared)",
                subtitle: "", body: "Open Totality to accept or decline.", thread: roomID, target: target, date: date
            )
        }
        if message == .invite {
            return AppNotification(
                id: "messages.request.\(roomID)", kind: MessagesNotifications.request, title: "Message request from \(who)",
                body: "Open Messages to accept or decline.", thread: roomID, target: target, date: date
            )
        }
        if message == .call { return call(from: who, room: roomID, body: "Voice call", id: eventID ?? "\(Int(date.timeIntervalSince1970 * 1000))", date: date) }
        let mentioned = asMention && mentions(ownUserID, in: message)
        // A group's rooms carry a plain marker for a name; the real one is encrypted inside the group.
        let isMarked = SharedRoomMarker.all.contains { $0.name == roomName }
        // The app leaves its groups' names on this phone for the share sheet, so they're here too.
        let place = channel.map { " in \($0.group)" } ?? (isDirect || roomName.isEmpty ? "" : isMarked ? " in a group" : " in \(roomName)")
        return AppNotification(
            id: "messages.\(roomID).\(Int(date.timeIntervalSince1970 * 1000))",
            kind: mentioned ? MessagesNotifications.mention : MessagesNotifications.message,
            title: mentioned ? "\(who) mentioned you\(place)" : "\(who)\(place)", subtitle: channel?.name,
            body: body(message, ownUserID: ownUserID), isPrivate: true, thread: roomID, target: target,
            actions: [.reply, .markRead], date: date
        )
    }

    /// The alert a missed call leaves, posted by the app once the ringing stops.
    public static func missedCall(from name: String, room: String, call: UUID, date: Date) -> AppNotification {
        self.call(from: name, room: room, body: "Missed voice call", id: call.uuidString.lowercased(), date: date)
    }

    /// Its target is a call and not a chat, so reading the chat's messages doesn't clear it. A tap opens the call or its history entry.
    private static func call(from name: String, room: String, body: String, id: String, date: Date) -> AppNotification {
        AppNotification(
            id: "messages.call.\(id)", kind: MessagesNotifications.message, title: name, subtitle: "", body: body, thread: room,
            target: NotificationTarget(module: .messages, kind: "call", item: room, call: id), date: date
        )
    }

    /// What an invitation to one of Totality's own rooms is to, or nil for a chat.
    static func inviteTo(_ roomName: String) -> String? {
        switch roomName {
        case SharedRoomMarker.group.name: "invited you to a group"
        case SharedRoomMarker.groupChannel.name: "added you to a group channel"
        case SharedRoomMarker.groupDoc.name, SharedRoomMarker.reader.name: "shared a doc with you"
        case SharedRoomMarker.tasks.name: "shared a list with you"
        case SharedRoomMarker.social.name: "shared posts with you"
        default: nil
        }
    }

    /// Whether a text or caption @mentions this account.
    static func mentions(_ ownUserID: String?, in message: PushedMessage) -> Bool {
        guard let own = ownUserID.flatMap(MessagesPeople.handle(of:)) else { return false }
        switch message {
        case .text(let text): return MentionText.mentions(own, in: text)
        case .image(let filename, let caption), .video(let filename, let caption):
            return !ViewOnce.isViewOnce(filename: filename) && MentionText.mentions(own, in: caption ?? "")
        default: return false
        }
    }

    /// What the alert says. Open-once media never shows a caption or a preview.
    static func body(_ message: PushedMessage, ownUserID: String?) -> String {
        switch message {
        case .text(let text): return text.isEmpty ? "New message" : MentionText.plain(text)
        case .image(let filename, let caption):
            if ViewOnce.isViewOnce(filename: filename) { return "New photo" }
            return caption.flatMap { $0.isEmpty ? nil : "Photo: \(MentionText.plain($0))" } ?? "Photo"
        case .video(let filename, let caption):
            if ViewOnce.isViewOnce(filename: filename) { return "New video" }
            return caption.flatMap { $0.isEmpty ? nil : "Video: \(MentionText.plain($0))" } ?? "Video"
        case .audio: return "Audio"
        case .file: return "File"
        case .location: return "Location"
        case .sticker: return "Sticker"
        case .poll(let question): return "Poll: \(question)"
        case .reaction: return "Reacted to your message"
        case .onceStatus(let json):
            guard let event = try? JSONDecoder().decode(OnceEvent.self, from: Data(json.utf8)) else { return "New message" }
            let what = event.media == .video ? "video" : "photo"
            switch event.kind {
            case .opened, .replayed, .unsaved: return "Opened your \(what)"
            case .screenshot: return "Took a screenshot of your \(what)"
            case .saved: return "Saved your \(what) in the chat"
            }
        case .call: return "Voice call"
        case .invite, .unknown: return "New message"
        }
    }
}
