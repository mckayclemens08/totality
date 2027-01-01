import Foundation
import TotalityCore

// What Messages shows, in plain types that don't depend on the Matrix SDK, so the screens and their
// logic work and test on every platform.

/// One conversation in the list, or a request someone sent.
public struct ChatSummary: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let title: String
    /// A first message from someone you haven't talked to. It stays a request until you accept it.
    public let isRequest: Bool
    /// Who sent the request, when it is one.
    public let from: String?
    public let lastMessage: String?
    public let lastActivity: Date?
    public internal(set) var unread: Int
    /// How many of the unread messages @mention you, counted on this phone.
    public internal(set) var mentions: Int
    /// A small group rather than a chat with one person.
    public let isGroup: Bool
    /// Where a group's photo is kept on the server. Group photos aren't end-to-end encrypted.
    public let photo: String?
    /// The Matrix ID of the one other person in a joined chat, for their public profile. Never set on a
    /// request: looking them up would only tell the directory the request was seen.
    public let otherPerson: String?
    /// The Matrix ID of whoever sent the last message, when it wasn't you. A group's row names them.
    public let lastSender: String?
    /// A broadcast channel: only its owner and admins post.
    public let isChannel: Bool
    /// Latest open-once status in the chat, so the Chats list can show its mark and label.
    public let lastOnce: LastOncePreview?
    /// Nobody else is in it any more. Only used to choose between two chats with the same person. It's never
    /// shown, because that would tell you what they did.
    public let isEmptied: Bool
    /// A chat of two that someone else was added to. It never stands for the person it was with.
    public let isCrowded: Bool
    /// Exact event/thread IDs for the latest message and unread mention, so alerts open the exact source.
    public let lastEventID: String?
    public let lastThreadID: String?
    public let mentionEventID: String?

    public init(
        id: String, title: String, isRequest: Bool = false, from: String? = nil,
        lastMessage: String? = nil, lastActivity: Date? = nil, unread: Int = 0, isGroup: Bool = false,
        photo: String? = nil, otherPerson: String? = nil, lastSender: String? = nil, isChannel: Bool = false,
        lastOnce: LastOncePreview? = nil, mentions: Int = 0, isEmptied: Bool = false, isCrowded: Bool = false,
        lastEventID: String? = nil, lastThreadID: String? = nil, mentionEventID: String? = nil
    ) {
        self.isEmptied = isEmptied
        self.isCrowded = isCrowded
        self.isChannel = isChannel
        self.mentions = mentions
        self.id = id
        self.lastSender = lastSender
        self.otherPerson = otherPerson
        self.isGroup = isGroup
        self.photo = photo
        self.title = title
        self.isRequest = isRequest
        self.from = from
        self.lastMessage = lastMessage
        self.lastActivity = lastActivity
        self.unread = unread
        self.lastOnce = lastOnce
        self.lastEventID = lastEventID
        self.lastThreadID = lastThreadID
        self.mentionEventID = mentionEventID
    }

    public var canLinkCalendarCall: Bool {
        !isRequest && !isGroup && !isChannel && otherPerson?.isEmpty == false
    }

    /// The same chat under another name, such as the person's name in place of the server's "2 people".
    public func titled(_ title: String) -> ChatSummary {
        ChatSummary(
            id: id, title: title, isRequest: isRequest, from: from, lastMessage: lastMessage,
            lastActivity: lastActivity, unread: unread, isGroup: isGroup, photo: photo,
            otherPerson: otherPerson, lastSender: lastSender, isChannel: isChannel, lastOnce: lastOnce,
            mentions: mentions, isEmptied: isEmptied, isCrowded: isCrowded,
            lastEventID: lastEventID, lastThreadID: lastThreadID, mentionEventID: mentionEventID
        )
    }

    /// Newest first. Chats with no activity yet go last, in a stable order.
    public static func newestFirst(_ a: ChatSummary, _ b: ChatSummary) -> Bool {
        switch (a.lastActivity, b.lastActivity) {
        case let (x?, y?) where x != y: x > y
        case (_?, nil): true
        case (nil, _?): false
        default: a.id < b.id
        }
    }
}

/// Summary status for an open-once photo or video shown on a Chats list row.
public struct LastOncePreview: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable, Equatable {
        case incomingNewPhoto
        case incomingNewVideo
        case incomingOpenedPhoto
        case incomingOpenedVideo
        case outgoingDelivered
        case outgoingOpened
    }

    public let kind: Kind
    public let label: String

    public init(kind: Kind, label: String) {
        self.kind = kind
        self.label = label
    }

    public var isNew: Bool {
        kind == .incomingNewPhoto || kind == .incomingNewVideo
    }
}

/// One message in a conversation.
public struct ChatMessage: Identifiable, Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case sending
        /// It didn't go. `canRetry` is false when the server refused it outright.
        case failed(canRetry: Bool)
        case sent
    }

    public enum OnceNoticeKind: Sendable, Equatable {
        case screenshot
        case saved(media: ViewOnce.MediaKind, targetSender: String)
        /// Stands in for everything sent before this person joined. Those keys were never theirs, so the
        /// messages won't open later either.
        case beforeYouJoined
    }

    public enum Kind: Sendable, Equatable {
        case text
        /// A photo, sealed on the sender's device. Its size helps lay it out before it opens.
        case photo(width: Int?, height: Int?)
        /// A short video, sealed the same way.
        case video(seconds: Double?)
        /// Removed by its sender. Only the fact that something was there remains.
        case deleted
        /// Quiet status line in the chat: an open-once screenshot, saving in chat, or where your history starts.
        case onceNotice(OnceNoticeKind)
    }

    public let id: String
    /// The Matrix event ID survives reopening the room and loading a different timeline.
    public let matrixEventID: String?
    public var preview: ChatPreview?
    public var attachmentName: String?
    /// Opaque filename prefix assigned before handing the attachment to the send queue.
    public var uploadID: UUID?
    #if DEBUG
    var sampleOfflineHint = false
    #endif
    public var encryptionFailed = false
    public var threadRoot: String?
    public var threadActivity: ThreadActivity?
    public let sender: String
    /// The text, or a short description for a photo or a deleted message.
    public let body: String
    public let isOwn: Bool
    public let time: Date
    public let state: State
    /// False when this device hasn't got the key yet. The body is then a placeholder.
    public let decrypted: Bool
    /// Someone else in the chat has read up to this message or past it.
    public var seen: Bool
    /// When someone last read this far, shown beside "Read".
    public var readAt: Date?
    public let kind: Kind
    public let reactions: [ChatReaction]
    public internal(set) var replyTo: ReplyPreview?
    public let isEdited: Bool
    public let isPlainText: Bool
    public var canEdit: Bool {
        isOwn && isPlainText && decrypted && kind == .text && state == .sent && !viewOnce
            && !onceGone && matrixEventID != nil && SharedContentLink.parse(body) == nil
    }
    /// The server has it, so it can be replied to.
    public let canReply: Bool
    /// A photo or video sent to be opened once.
    public let viewOnce: Bool
    /// How long it stays on screen once opened, in seconds.
    public let onceSeconds: Int
    /// Optional caption sealed inside the encrypted media event.
    public let caption: String?
    /// A server event ID exists only once the source can be checked independently of this timeline.
    public let eventID: String?
    /// True only for a photo explicitly sent without a disappearing restriction.
    public let sentWithoutPhotoRestriction: Bool
    /// For a view-once item: someone other than the sender has opened it (or, on the receiving
    /// side, you have). Nothing else sets this.
    public var opened: Bool
    /// First open timestamp per user Matrix ID.
    public var openedBy: [String: Date]
    /// One-time replay timestamp per user Matrix ID.
    public var replayedBy: [String: Date]
    /// Matrix ID of the person who saved this open-once item in the chat, if saved.
    public var savedBy: String?
    /// For an open-once item: its sender's app has removed it from the server (used up, removed from the
    /// chat, or expired), so only what happened to it is left.
    public var onceGone: Bool
    /// Whether an open-once item was saved and then removed from the chat.
    public var onceRemovedFromChat: Bool

    var appointmentText: String? {
        guard !isOwn, kind == .text, state == .sent, decrypted, !viewOnce, !onceGone, !isSavedOnce,
              !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return body
    }

    public init(
        id: String, sender: String, body: String, isOwn: Bool, time: Date,
        state: State = .sent, decrypted: Bool = true, seen: Bool = false,
        kind: Kind = .text, reactions: [ChatReaction] = [], replyTo: ReplyPreview? = nil, canReply: Bool = true,
        viewOnce: Bool = false, opened: Bool = false,
        onceSeconds: Int = ViewOnce.defaultDurationSeconds, caption: String? = nil,
        openedBy: [String: Date] = [:], replayedBy: [String: Date] = [:], savedBy: String? = nil,
        onceGone: Bool = false, onceRemovedFromChat: Bool = false, matrixEventID: String? = nil,
        eventID: String? = nil, sentWithoutPhotoRestriction: Bool = false,
        isEdited: Bool = false, isPlainText: Bool = true
    ) {
        self.id = id
        self.matrixEventID = matrixEventID
        self.isEdited = isEdited
        self.isPlainText = isPlainText
        self.sender = sender
        self.body = body
        self.isOwn = isOwn
        self.time = time
        self.state = state
        self.decrypted = decrypted
        self.seen = seen
        self.kind = kind
        self.reactions = reactions
        self.replyTo = replyTo
        self.canReply = canReply
        self.viewOnce = viewOnce
        self.onceSeconds = onceSeconds
        self.caption = caption
        self.eventID = eventID
        self.sentWithoutPhotoRestriction = sentWithoutPhotoRestriction
        self.opened = opened || !openedBy.isEmpty
        self.openedBy = openedBy
        self.replayedBy = replayedBy
        self.savedBy = savedBy
        self.onceGone = onceGone
        self.onceRemovedFromChat = onceRemovedFromChat
    }

    /// Only your own messages, and only once they exist on the server or failed to get there.
    public var canDelete: Bool {
        if case .onceNotice = kind { return false }
        if onceGone { return false }
        return isOwn && kind != .deleted
    }
    /// Text you can copy. Photos and deleted messages have none.
    public var copyableText: String? { kind == .text && decrypted && SharedContentLink.parse(body) == nil ? body : nil }
    public var isPhoto: Bool { if case .photo = kind { true } else { false } }
    public var isVideo: Bool { if case .video = kind { true } else { false } }
    public var isOnceNotice: Bool { if case .onceNotice = kind { true } else { false } }
    public var isSavedOnce: Bool { viewOnce && !onceGone && savedBy != nil }

    func allowsPhotoCopy(in disappearing: DisappearingState) -> Bool {
        isPhoto && state == .sent && decrypted && eventID != nil && sentWithoutPhotoRestriction
            && !viewOnce && !onceGone && !onceRemovedFromChat
            && savedBy == nil && !disappearing.covers(self)
    }
}

/// One reaction on a message: which emoji, how many people, and whether you're one of them.
public struct ChatReaction: Sendable, Equatable, Hashable {
    public let key: String
    public let count: Int
    public let mine: Bool

    public init(key: String, count: Int, mine: Bool) {
        self.key = key
        self.count = count
        self.mine = mine
    }
}

/// The message a reply answers, shown above it.
public struct ReplyPreview: Sendable, Equatable {
    public let sender: String
    public let text: String

    public let eventID: String?

    public init(sender: String, text: String, eventID: String? = nil) {
        self.eventID = eventID
        self.sender = sender
        self.text = text
    }
}

/// The few reactions a long press offers: four, so they fit in one row of the menu.
public enum QuickReactions {
    public static let all = ["❤️", "😂", "👍", "😢"]
    /// What a double tap puts on a message.
    public static let heart = "❤️"
}

/// Whether the device can reach the Matrix server right now.
public enum Connection: Sendable, Equatable {
    case connecting, online, offline
}

public enum MessagesError: Error, Equatable, Sendable {
    case notSignedIn
    case notAUsername
    case ownUsername
    case noSuchPerson
    case notEncrypted
    case missingKeys
    case offline
    case deliveryUnknown
    /// The room isn't a chat, so the app has gone to where it is instead.
    case notAChat(RoomPlace)
    case failed(String)

    public var message: String {
        switch self {
        case .notSignedIn: "Sign in to Totality to use Messages."
        case .notAUsername: "That isn't a Totality username."
        case .ownUsername: "That's your own username."
        case .noSuchPerson: "There's no one with that username."
        case .missingKeys: "Couldn’t encrypt the message. Check this device’s keys."
        case .notEncrypted: "That chat isn't end-to-end encrypted, so nothing was sent."
        case .offline: "You're offline. Try again when you're connected."
        case .deliveryUnknown: "Delivery couldn’t be confirmed. Check the chat."
        case .notAChat: "That isn't a chat."
        case .failed(let reason): reason
        }
    }
}

public enum MessagesUsername {
    /// A typed username as the server knows it: an @ in front and spaces around are dropped, and it's
    /// lower case. Nil unless it follows the rule handles are claimed under.
    public static func normalized(_ typed: String) -> String? {
        let name = String(typed.trimmingCharacters(in: .whitespacesAndNewlines).drop { $0 == "@" }).lowercased()
        return name.wholeMatch(of: /[a-z0-9_]{3,24}/) != nil ? name : nil
    }

    /// A username's Matrix ID on Totality's server.
    public static func matrixID(_ username: String) -> String { "@\(username.lowercased()):usetotality.com" }

    /// `@name:usetotality.com` shown as `name`. Anything else is shown as it is.
    public static func display(_ matrixID: String) -> String {
        guard matrixID.hasPrefix("@"), let colon = matrixID.firstIndex(of: ":") else { return matrixID }
        return String(matrixID[matrixID.index(after: matrixID.startIndex)..<colon])
    }
}

/// The SDK describes every list as a series of changes. This applies them to an array, ignoring any
/// change that points past the end rather than crashing on it.
public enum ListChange<Element> {
    case append([Element])
    case clear
    case pushFront(Element)
    case pushBack(Element)
    case popFront
    case popBack
    case insert(Int, Element)
    case set(Int, Element)
    case remove(Int)
    case truncate(Int)
    case reset([Element])

    public func apply(to list: inout [Element]) {
        switch self {
        case .append(let values): list += values
        case .clear: list = []
        case .pushFront(let value): list.insert(value, at: 0)
        case .pushBack(let value): list.append(value)
        case .popFront: if !list.isEmpty { list.removeFirst() }
        case .popBack: if !list.isEmpty { list.removeLast() }
        case .insert(let index, let value): list.insert(value, at: min(max(index, 0), list.count))
        case .set(let index, let value): if list.indices.contains(index) { list[index] = value }
        case .remove(let index): if list.indices.contains(index) { list.remove(at: index) }
        case .truncate(let length): list = Array(list.prefix(max(length, 0)))
        case .reset(let values): list = values
        }
    }
}

extension ChatMessage {
    /// Marks each of your messages as seen when someone else has read it or anything after it.
    /// `readUpTo` is the index of the newest message someone else has read, if any.
    public static func markingSeen(_ messages: [ChatMessage], readUpTo: Int?, at time: Date? = nil) -> [ChatMessage] {
        guard let readUpTo else { return messages }
        return messages.enumerated().map { index, message in
            var message = message
            message.seen = message.isOwn && index <= readUpTo
            message.readAt = message.seen ? time : nil
            return message
        }
    }
}

/// What a signed-in Messages connection can do. The Matrix one is the real thing; tests use a fake.
public protocol MessagesService: AnyObject, Sendable {
    var composerStore: ComposerStore? { get }
    /// The account this connection belongs to, so a different sign-in gets a different connection.
    var account: String { get }
    var userID: String { get }
    func observeChats(_ onChange: @escaping @Sendable ([ChatSummary]) -> Void) async throws
    func observeConnection(_ onChange: @escaping @Sendable (Connection) -> Void)
    func observeSharedRoomMembership(_ onChange: @escaping @Sendable () -> Void)
    /// Says which app-owned room (a group, a shared list or doc) just got something from someone else.
    func observeSharedRoomPosts(_ onPost: @escaping @Sendable (String) -> Void)
    func accept(_ chat: String) async throws
    func decline(_ chat: String) async throws
    /// Declines the request and ignores its sender, so nothing more arrives from them.
    func block(_ chat: String) async throws
    /// Finds the direct chat with that username, or starts an encrypted one. Returns its ID.
    func startChat(with username: String) async throws -> String
    func openChat(_ chat: String) async throws -> any ChatChannel
    /// What a room is, so an alert opens where it belongs. Missing while this device hasn't heard of it yet.
    func place(of room: String) async -> RoomPlace
    /// Starts an encrypted group with these usernames. It has no name of its own: a Matrix room
    /// name isn't end-to-end encrypted, so the group is shown by who's in it.
    func startGroup(with usernames: [String], name: String?, photo: GroupPhoto?) async throws -> String
    /// A group's photo. These are stored on the server without end-to-end encryption.
    func groupPhoto(_ location: String) async throws -> Data
    /// Ignores this person, so nothing more from them arrives, and leaves your chat with them.
    func block(person: String, leaving chat: String?) async throws
    func blocked() async throws -> [String]
    func unblock(_ person: String) async throws
    func leave(_ chat: String) async throws
    /// Starts a broadcast channel: an encrypted room where only you and `admins` can post. Its ID.
    func startChannel(name: String, admins: [String]) async throws -> String
    func startChannel(name: String, admins: [String], reactions: Bool) async throws -> String
    /// Invites people to a channel you own or help run. Refuses past `ChannelLimits.maxMembers`.
    func invite(_ usernames: [String], toChannel chat: String) async throws
    /// Backs up message keys under the secret from the recovery key, or opens the backup with it, which
    /// also verifies this device. Nil when this device doesn't have the recovery key. Never resets.
    func settleKeys(recoverySecret: String?) async -> MessageKeys
    /// Only when the person chose it, after being told what it costs: the backup on the server can't
    /// be opened with this account's recovery secret, so it's repaired if it can be and otherwise
    /// replaced by a new one under the same secret. The old backup's history can't come to a new phone.
    func startNewBackup(recoverySecret: String) async -> MessageKeys
    func wakeSync() async
    /// Stops syncing while the app is suspended. iOS kills an app that's suspended mid-write to the
    /// message store, because it sits in the folder shared with the notification extension.
    func pauseSync() async
    /// Mutes or unmutes the chat's room on the homeserver, so it stops (or starts) sending pushes.
    func setMuted(_ chat: String, muted: Bool, isOneToOne: Bool) async throws
    func stop() async
    /// Searches encrypted message history through the Matrix SDK search index (D3 / MSG-28).
    func searchMessageContent(_ query: String) async -> [MessageSearchResult]
    func searchMessagePage(_ query: String, throughPage: Int) async -> MessageSearchPage
    /// Marks a conversation read on the server (MSG-34).
    func markChatRead(_ chat: String) async
}

public extension MessagesService {
    func searchMessageContent(_ query: String) async -> [MessageSearchResult] { [] }
    func searchMessagePage(_ query: String, throughPage: Int) async -> MessageSearchPage {
        MessageSearchPage(results: await searchMessageContent(query))
    }
    func markChatRead(_ chat: String) async {}
}

/// Where a room a push or link names is shown.
public enum RoomPlace: Sendable, Equatable {
    case chat
    /// Someone new asking to chat, answered from the list.
    case request
    /// An invitation to a group, or to a channel or doc that came with it.
    case groupInvite
    case groupChannel
    /// A group's own room, or one of its docs.
    case group
    /// Another module's room, such as a shared list.
    case module(ModuleID)
    case missing
}

public extension MessagesService {
    func place(of room: String) async -> RoomPlace { .chat }
    var composerStore: ComposerStore? { nil }
    func observeSharedRoomMembership(_ onChange: @escaping @Sendable () -> Void) {}
    func observeSharedRoomPosts(_ onPost: @escaping @Sendable (String) -> Void) {}
    func wakeSync() async {}
    func pauseSync() async {}
    func setMuted(_ chat: String, muted: Bool, isOneToOne: Bool) async throws {}
    func startNewBackup(recoverySecret: String) async -> MessageKeys {
        .failed("Messages couldn't start a new backup here.")
    }
}

/// Result of opening an appointment's linked event in its original chat.
public enum AppointmentMessageLookup: Sendable, Equatable {
    case available(ChatMessage), deleted, unavailable
}

/// One open conversation.
public protocol ChatChannel: AnyObject, Sendable {
    var composerStore: ComposerStore? { get }
    func downloadFile(_ message: String) async throws -> Data
    func upload(_ attachment: ComposerUpload, uploadID: UUID, replyingTo: String?,
                progress: @escaping @Sendable (Double) -> Void) async throws
    var title: String { get }
    func observe(
        messages: @escaping @Sendable ([ChatMessage]) -> Void,
        typing: @escaping @Sendable ([String]) -> Void
    ) async
    func searchEarlier() async throws -> Bool
    func loadEarlier() async
    func appointmentMessage(eventID: String) async -> AppointmentMessageLookup
    /// Replaces the original event in this room.
    func edit(eventID: String, text: String) async throws
    /// Sends text, as a reply when `replyingTo` names a message.
    func send(_ text: String, replyingTo: String?) async throws
    /// Queues one part of a share. If submission may have succeeded, throws deliveryUnknown.
    func sendSharedText(_ text: String) async throws
    /// Sends a photo. The SDK seals it on this device before it's uploaded, and the key travels inside
    /// the encrypted message.
    func sendPhoto(_ photo: OutgoingPhoto, replyingTo: String?) async throws
    /// Sends a short video, sealed the same way as a photo. Its file is removed once it's queued.
    func sendVideo(_ video: OutgoingVideo, replyingTo: String?) async throws
    func retry(_ message: String) async throws
    /// Adds your reaction, or takes it away if it's already there.
    func toggleReaction(_ key: String, on message: String) async throws
    /// Removes your message for everyone in the chat.
    func discardExpiredText(_ event: String, own: Bool) -> Bool
    func delete(_ message: String) async throws
    /// A photo's bytes, opened on this device. `thumbnail` asks for the small version.
    func photo(_ message: String, thumbnail: Bool) async throws -> Data
    func photoForLibraryCopy(_ message: String) async throws -> Data
    func validatePhotoCopy(_ message: String, event: String) async throws
    func photoCopyIsCurrent(_ message: String, event: String) -> Bool
    /// A video's bytes, opened on this device.
    func video(_ message: String) async throws -> Data
    /// This chat's ID, so per-chat settings on this device can be kept apart.
    var id: String { get }
    /// The other person in a one-to-one chat. Nil in a group.
    var otherPerson: String? { get }
    /// People in a one-to-one chat who aren't you or the person it's with. Anything sent reaches them too.
    var extraPeople: [String] { get }
    /// False when the list of who's in a one-to-one chat couldn't be read, so `extraPeople` says nothing.
    var knowsPeople: Bool { get }
    var isGroup: Bool { get }
    /// The chat's disappearing setting, now and whenever someone changes it.
    /// A group's name and photo. Matrix keeps both outside the encryption, which the screens say.
    func rename(_ name: String?) async throws
    func setPhoto(_ photo: GroupPhoto?) async throws
    var photo: String? { get }
    /// A room another part of the app runs, such as a group's channel, by its fixed marker: its name,
    /// people and settings aren't changed from the chat screen.
    var isManaged: Bool { get }
    /// A group's channel this person's role can read but not post in. The server refuses their posts too.
    var isReadOnly: Bool { get }
    func openThread(root: String) async throws -> any ChatChannel
    func loadThreads() async throws -> ChannelThreadPage
    func observePins(_ refresh: @escaping @Sendable () -> Void)
    func loadPins() async throws -> ChannelPins
    func setPin(_ target: String, pinned: Bool) async throws

    func observeDisappearing(_ onChange: @escaping @Sendable (DisappearingState) -> Void) async
    func setDisappearing(_ setting: Disappearing) async throws
    /// A private receipt when `share` is off, so your own devices still know what you've read.
    func markRead(share: Bool) async
    func setTyping(_ typing: Bool) async
    func close()
    /// Nil in a chat or group. In a broadcast channel, what you can do there.
    var channelAccess: ChannelAccess? { get }
    /// The Matrix ID of a channel's owner, so a follower can message them privately.
    var channelOwner: String? { get }
    /// People in a channel, followers and admins together, invited ones included.
    var channelMembers: Int { get }
    /// Everyone joined or invited, with their power levels. Throws when the list couldn't be read.
    func members() async throws -> [ChatMember]
    /// Of `channelMembers`, how many are invited and haven't accepted.
    var channelInvited: Int { get }
    /// Takes back an invite that hasn't been accepted.
    func cancelInvite(_ person: String) async throws
    /// Makes someone an admin, or takes it away. Only the owner may.
    func setAdmin(_ person: String, to isAdmin: Bool) async throws
    /// Tells Totality's server's admins about this chat. Nothing from the chat goes with it.
    func report(_ reason: String) async throws
    /// Sends an end-to-end encrypted open-once status event (opened, replayed, screenshot, saved, unsaved).
    func sendOnceEvent(_ event: OnceEvent) async throws
}

public extension ChatChannel {
    var knowsPeople: Bool { true }
    var composerStore: ComposerStore? { nil }
    func downloadFile(_ message: String) async throws -> Data { throw MessagesError.offline }
    func upload(_ attachment: ComposerUpload, uploadID: UUID, replyingTo: String?,
                progress: @escaping @Sendable (Double) -> Void) async throws {
        throw MessagesError.failed("Attachments aren’t available in this chat.")
    }
    func discardExpiredText(_ event: String, own: Bool) -> Bool { false }
    var isManaged: Bool { false }
    var isReadOnly: Bool { false }
    func openThread(root: String) async throws -> any ChatChannel { throw MessagesError.failed("Couldn’t open thread.") }
    func loadThreads() async throws -> ChannelThreadPage { throw MessagesError.failed("Couldn’t load threads.") }
    func observePins(_ refresh: @escaping @Sendable () -> Void) {}
    func loadPins() async throws -> ChannelPins { throw MessagesError.failed("Couldn’t load pins.") }
    func setPin(_ target: String, pinned: Bool) async throws { throw MessagesError.failed("Couldn’t update pins.") }

    func edit(eventID: String, text: String) async throws { throw MessagesError.failed("Couldn’t edit message.") }
    func searchEarlier() async throws -> Bool { true }
    func appointmentMessage(eventID: String) async -> AppointmentMessageLookup { .unavailable }

    func photoForLibraryCopy(_ message: String) async throws -> Data {
        try await photo(message, thumbnail: false)
    }

    func validatePhotoCopy(_ message: String, event: String) async throws { throw PhotoCopyError.unavailable }
    func photoCopyIsCurrent(_ message: String, event: String) -> Bool { false }

    func sendSharedText(_ text: String) async throws {
        try await send(text, replyingTo: nil)
    }

    func members() async throws -> [ChatMember] { [] }
    var channelInvited: Int { 0 }
    func cancelInvite(_ person: String) async throws {
        throw MessagesError.failed("Invites can't be taken back here.")
    }
    func setAdmin(_ person: String, to isAdmin: Bool) async throws {
        throw MessagesError.failed("Admins can't be changed here.")
    }
    func report(_ reason: String) async throws {
        throw MessagesError.failed("Reports aren't available here.")
    }
    func sendOnceEvent(_ event: OnceEvent) async throws {}
    var channelAccess: ChannelAccess? { nil }
    var channelOwner: String? { nil }
    var channelMembers: Int { 0 }
}

public extension MessagesService {
    func startChannel(name: String, admins: [String], reactions: Bool) async throws -> String {
        guard reactions else { throw MessagesError.failed("This service can’t turn reactions off.") }
        return try await startChannel(name: name, admins: admins)
    }
    func startChannel(name: String, admins: [String]) async throws -> String {
        throw MessagesError.failed("Channels aren't available here.")
    }
    func invite(_ usernames: [String], toChannel chat: String) async throws {
        throw MessagesError.failed("Channels aren't available here.")
    }
}

/// Whether this account's message history is backed up under the recovery key, and this device verified.
public enum MessageKeys: Equatable, Sendable {
    case checking
    /// Backed up, and this device is verified by the account's own keys.
    case backedUp
    /// This device doesn't have the account's recovery key yet, so it can't back up or be verified.
    case needsRecoveryKey
    /// History is backed up from another device, and entering the recovery key here restores it.
    case canRestore
    /// A backup exists, but this account's recovery key doesn't open it.
    case doesntOpen
    case failed(String)

    /// Said plainly in Messages' menu.
    public var summary: String? {
        switch self {
        case .checking: nil
        case .backedUp: "Your message history is backed up with your recovery key, and this device is verified."
        case .needsRecoveryKey: "Messages works without your recovery key, but a new phone won't get your history until it's on this one."
        case .canRestore: "Your message history is backed up. Enter your recovery key to restore it on this device."
        case .doesntOpen: "Backup is paused. New messages aren’t being saved for a new phone."
        case .failed(let reason): reason
        }
    }
}

/// When this device may hand Messages the secret that locks an account's key backup: only for the
/// account that owns this device's content key, and only once that key is in the account's backup, so
/// the recovery key can bring it back on a new device. Anything else would lock one person's history
/// with another person's key, or with a key nothing can restore.
public enum RecoverySecretRule {
    public static func allows(keyOwner: String?, account: String, joinedBackup: Bool) -> Bool {
        joinedBackup && keyOwner == account
    }
}

/// What a message that won't open says, which depends on who sent it. Someone else's message usually
/// opens once their device shares its key. One of your own from an earlier install of Totality only
/// opens if its key reached the backup; if that install never had one, the key went with it.
public enum LockedMessage {
    /// Shown in place of the text.
    public static func placeholder(isOwn: Bool) -> String {
        isOwn ? "Can't be opened on this device" : "Waiting for this message's key"
    }

    /// Shown under it.
    public static func note(isOwn: Bool) -> String {
        isOwn
            ? "Sent from an earlier install of Totality. Its key stayed on that install, so this device can't open it."
            : "It will open once the sender's device shares the key, usually when they're next online."
    }

    /// In place of everything sent before you were in the room.
    public static let beforeYouJoined = "Messages from before you joined can't be opened"

    /// Restoring only helps your own messages, and only once a backup exists to restore from.
    public static func offersRestore(isOwn: Bool, keys: MessageKeys) -> Bool {
        isOwn && keys == .canRestore
    }

    public static let restoreLabel = "Restore with your recovery key"
}

/// Opens a connection for an account. Throws `notSignedIn` when there's no Totality sign-in.
public typealias MessagesConnector = @Sendable (_ account: String) async throws -> any MessagesService

/// Read receipts and typing are on by default (owner, 2026-11-05), with one switch to stop sending yours.
/// Each person on a device has their own, by their Matrix ID. One who hasn't chosen yet keeps what the device
/// had from before they were apart.
public enum MessagesPreferences {
    public static let shareReadAndTypingKey = "messages.shareReadAndTyping"

    public static func shareReadAndTyping(_ defaults: UserDefaults = .standard, user: String?) -> Bool {
        value(shareReadAndTypingKey, defaults, user) as? Bool ?? true
    }

    static func setShareReadAndTyping(_ on: Bool, _ defaults: UserDefaults, user: String) {
        defaults.set(on, forKey: shareReadAndTypingKey + "." + user)
    }

    public static let shareTypingKey = "messages.shareTyping"

    /// Follows the receipts choice until it's set by itself, because one switch used to cover both.
    public static func shareTyping(_ defaults: UserDefaults = .standard, user: String?) -> Bool {
        value(shareTypingKey, defaults, user) as? Bool ?? shareReadAndTyping(defaults, user: user)
    }

    static func setShareTyping(_ on: Bool, _ defaults: UserDefaults, user: String) {
        defaults.set(on, forKey: shareTypingKey + "." + user)
    }

    private static func value(_ key: String, _ defaults: UserDefaults, _ user: String?) -> Any? {
        user.flatMap { defaults.object(forKey: key + "." + $0) } ?? defaults.object(forKey: key)
    }
}

extension MessagesPreferences {
    public static let newChatsDisappearKey = "messages.newChatsDisappear"

    /// What a chat you start gets for its timer. Off unless you pick one.
    public static func newChatsDisappear(_ defaults: UserDefaults = .standard, user: String?) -> Disappearing {
        (value(newChatsDisappearKey, defaults, user) as? String).flatMap(Disappearing.init(rawValue:)) ?? .off
    }

    static func setNewChatsDisappear(_ setting: Disappearing, _ defaults: UserDefaults, user: String) {
        defaults.set(setting.rawValue, forKey: newChatsDisappearKey + "." + user)
    }
}

/// How far someone had read a chat when they last left it, for messages that go after viewing. Two people on
/// one device can be in the same chat, so it's kept for each.
public enum ViewedMark {
    static func key(room: String, user: String?) -> String {
        "messages.viewedUpTo." + (user.map { $0 + "." } ?? "") + room
    }

    public static func read(room: String, user: String?, _ defaults: UserDefaults = .standard) -> Date? {
        let key = key(room: room, user: user)
        // A mark from before they were apart goes to the first person to open the chat, and to nobody after.
        let old = Self.key(room: room, user: nil)
        if user != nil, let legacy = defaults.object(forKey: old) {
            if defaults.object(forKey: key) == nil { defaults.set(legacy, forKey: key) }
            defaults.removeObject(forKey: old)
        }
        return defaults.object(forKey: key) as? Date
    }

    static func save(_ date: Date, room: String, user: String?, _ defaults: UserDefaults) {
        defaults.set(date, forKey: key(room: room, user: user))
    }
}

/// How open-once photos and videos are marked inside the encrypted message content.
/// Everything about them — type, timer, caption, and status events — stays inside the encrypted room.
public enum ViewOnce {
    public enum MediaKind: String, Codable, Sendable, Equatable {
        case photo
        case video
    }

    public static let filename = "totality-once.jpg"
    public static let openedKey = "app.totality.opened"
    public static let defaultDurationSeconds = 10
    public static let durationChoices = [3, 5, 10, 15, 30]
    /// Unopened open-once photos and videos expire after 30 days.
    public static let expiryInterval: TimeInterval = 30 * 86_400

    public static func filename(for media: MediaKind, seconds: Int = defaultDurationSeconds) -> String {
        let clamped = min(max(seconds, 1), 60)
        let ext = media == .video ? "mp4" : "jpg"
        return "totality-once-\(clamped)s.\(ext)"
    }

    public static func parse(filename: String) -> (mediaKind: MediaKind, seconds: Int)? {
        if filename == Self.filename { return (.photo, defaultDurationSeconds) }
        if filename == "totality-once.mp4" { return (.video, defaultDurationSeconds) }
        guard filename.hasPrefix("totality-once-") else { return lenient(filename) }
        let mediaKind: MediaKind
        let suffix: String
        if filename.hasSuffix("s.jpg") {
            mediaKind = .photo
            suffix = "s.jpg"
        } else if filename.hasSuffix("s.mp4") {
            mediaKind = .video
            suffix = "s.mp4"
        } else {
            return lenient(filename)
        }
        let middle = filename.dropFirst("totality-once-".count).dropLast(suffix.count)
        guard let seconds = Int(middle), (1...60).contains(seconds) else { return lenient(filename) }
        return (mediaKind, seconds)
    }

    /// Any other "totality-once…" name is still open-once media, just in a shape this version doesn't
    /// know (a new extension, a duration outside today's range). Showing it as an ordinary photo would
    /// leak a view-once picture, so it's treated as open-once with the default time (a friend saw one as
    /// a plain photo bubble, 2026-12-15).
    private static func lenient(_ filename: String) -> (mediaKind: MediaKind, seconds: Int)? {
        let lower = filename.lowercased()
        guard lower.hasPrefix("totality-once") else { return nil }
        let video = [".mp4", ".mov", ".m4v"].contains { lower.hasSuffix($0) }
        return (video ? .video : .photo, defaultDurationSeconds)
    }

    public static func isViewOnce(filename: String) -> Bool { parse(filename: filename) != nil }

    /// What happens to open-once media, shown before sending.
    public static let explanation = "Opens once, with one replay. In a one-to-one chat, the sender’s app removes the message from the server after the replay, the next time they open the chat. Unsaved ones go after 30 days even if unopened. In groups, the app waits 30 days so everyone gets a turn. You can save it in chat while it’s open, and the sender is told. Nothing can stop a screenshot or another camera. The sender is told if Totality notices a screenshot."
}

/// Encrypted timeline payload recording what happened to an open-once photo or video.
public struct OnceEvent: Codable, Sendable, Equatable {
    public static let messageType = "app.totality.once.status"

    public enum Kind: String, Codable, Sendable, Equatable {
        case opened
        case replayed
        case screenshot
        case saved
        case unsaved
    }

    public let targetID: String
    public let kind: Kind
    public let media: ViewOnce.MediaKind?
    public let mediaSender: String?

    public init(targetID: String, kind: Kind, media: ViewOnce.MediaKind? = nil, mediaSender: String? = nil) {
        self.targetID = targetID
        self.kind = kind
        self.media = media
        self.mediaSender = mediaSender
    }
}

/// Lifecycle state evaluated for open-once bubbles.
public enum OnceRule {
    public enum ReceiverStatus: Sendable, Equatable {
        case unopened
        case canReplay
        case replayed
        /// Opened, then removed by the sender's app before a replay was used.
        case gone
        case expired
    }

    public enum SenderStatus: Sendable, Equatable {
        case sending
        case failed(canRetry: Bool)
        case delivered(Date)
        case opened(Date)
        case replayed(Date)
        case expired
    }

    public static func isExpired(_ message: ChatMessage, now: Date = .now) -> Bool {
        guard message.viewOnce, message.state == .sent, message.savedBy == nil,
              message.openedBy.isEmpty, !message.opened else { return false }
        return now.timeIntervalSince(message.time) >= ViewOnce.expiryInterval
    }

    public static func receiverStatus(
        for message: ChatMessage,
        ownUserID: String?,
        localOpenCount: Int = 0,
        now: Date = .now
    ) -> ReceiverStatus {
        if isExpired(message, now: now) { return .expired }
        let openedRemote = ownUserID.map { message.openedBy[$0] != nil } ?? message.opened
        let replayedRemote = ownUserID.map { message.replayedBy[$0] != nil } ?? false
        if message.onceGone {
            if replayedRemote { return .replayed }
            return openedRemote || localOpenCount > 0 ? .gone : .expired
        }
        let opens = max(localOpenCount, replayedRemote ? 2 : (openedRemote ? 1 : 0))
        switch opens {
        case 0: return .unopened
        case 1: return .canReplay
        default: return .replayed
        }
    }

    public static func senderStatus(
        for message: ChatMessage,
        ownUserID: String?,
        now: Date = .now
    ) -> SenderStatus {
        switch message.state {
        case .sending: return .sending
        case .failed(let canRetry): return .failed(canRetry: canRetry)
        case .sent: break
        }
        if isExpired(message, now: now) { return .expired }
        let replayedDates = message.replayedBy.compactMap { $0.key == ownUserID ? nil : $0.value }
        if let latest = replayedDates.max() { return .replayed(latest) }
        let openedDates = message.openedBy.compactMap { $0.key == ownUserID ? nil : $0.value }
        if let latest = openedDates.max() { return .opened(latest) }
        if message.opened { return .opened(message.time) }
        return .delivered(message.time)
    }

    public static func canOpen(
        _ message: ChatMessage,
        ownUserID: String?,
        localOpenCount: Int = 0,
        now: Date = .now
    ) -> Bool {
        guard message.viewOnce, !message.isOwn, message.decrypted,
              message.state == .sent, message.kind != .deleted, !message.isOnceNotice else { return false }
        let status = receiverStatus(for: message, ownUserID: ownUserID, localOpenCount: localOpenCount, now: now)
        return status == .unopened || status == .canReplay
    }

    public static func nextOpenKind(
        for message: ChatMessage,
        ownUserID: String?,
        localOpenCount: Int = 0
    ) -> OnceEvent.Kind {
        let status = receiverStatus(for: message, ownUserID: ownUserID, localOpenCount: localOpenCount)
        return status == .unopened ? .opened : .replayed
    }
}

/// Disappearing messages, per chat and off by default (owner, 2026-11-05).
public enum Disappearing: String, Sendable, Equatable, CaseIterable, Identifiable {
    case off
    case afterViewing
    case hour
    case day
    case week

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .off: "Off"
        case .afterViewing: "After viewing"
        case .hour: "After 1 hour"
        case .day: "After 24 hours"
        case .week: "After 7 days"
        }
    }

    /// What it really does, said plainly before it's turned on and while it's on.
    public var explanation: String {
        switch self {
        case .off:
            "Messages stay until someone deletes them."
        case .afterViewing:
            "Messages sent from now on go once they've been read. In a group, the first person to read one removes it for everyone. Someone who doesn't share read receipts never marks one read, so it stays until they do. On your phone, messages you've read go when you leave the chat."
        case .hour, .day, .week:
            "Messages sent from now on are hidden on everyone's phone \(timeWords). Each person's own messages are deleted for everyone the next time their app opens this chat. Earlier messages stay."
        }
    }

    /// How the timer reads in a sentence.
    public var timeWords: String {
        switch self {
        case .hour: "after 1 hour"
        case .day: "after 24 hours"
        case .week: "after 7 days"
        case .off, .afterViewing: ""
        }
    }

    /// The short form shown in the chat header and on messages.
    public var short: String {
        switch self {
        case .off: "Off"
        case .afterViewing: "Viewed"
        case .hour: "1h"
        case .day: "24h"
        case .week: "7d"
        }
    }

    /// How long a message lasts, for the timed choices.
    public var lifetime: TimeInterval? {
        switch self {
        case .hour: 3_600
        case .day: 86_400
        case .week: 7 * 86_400
        case .off, .afterViewing: nil
        }
    }

    /// Kept in the room's standard retention setting, which every member's app can read. The server
    /// can see that it's on and for how long, but never the messages.
    public static let afterViewingKey = "app.totality.after_viewing"

    public var stateJSON: String {
        switch self {
        case .off: "{}"
        case .afterViewing: "{\"\(Self.afterViewingKey)\":true}"
        case .hour, .day, .week: "{\"max_lifetime\":\(Int(lifetime! * 1000))}"
        }
    }

    public init(stateJSON: String) {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(stateJSON.utf8))) as? [String: Any] else {
            self = .off
            return
        }
        if object[Self.afterViewingKey] as? Bool == true {
            self = .afterViewing
        } else if let ms = (object["max_lifetime"] as? NSNumber)?.doubleValue, ms > 0 {
            self = ms <= 3_600_000 ? .hour : ms <= 86_400_000 ? .day : .week
        } else {
            self = .off
        }
    }
}

/// A chat's disappearing setting, when it took effect, and who chose it. Only messages sent after
/// `since` are affected, so turning it on never reaches back into earlier history.
public struct DisappearingState: Sendable, Equatable {
    public let setting: Disappearing
    public let since: Date?
    /// Someone else who chose it. Nil when it was you.
    public let changedBy: String?

    public init(setting: Disappearing, since: Date?, changedBy: String? = nil) {
        self.setting = setting
        self.since = since
        self.changedBy = changedBy
    }

    public static let off = DisappearingState(setting: .off, since: nil)

    /// True when this message was sent while the setting was on. Without a start time, nothing is.
    func covers(_ message: ChatMessage) -> Bool {
        guard setting != .off, let since else { return false }
        return message.time >= since
    }
}

/// Which messages a disappearing chat still shows, and which of your own to remove from the server.
public enum DisappearingRule {
    /// Hides other people's messages once they've expired here, even if their sender hasn't removed
    /// them yet. `viewedUpTo` is the newest message time you'd already seen when you last left the chat.
    public static func visible(
        _ messages: [ChatMessage], state: DisappearingState, now: Date, viewedUpTo: Date?
    ) -> [ChatMessage] {
        let setting = state.setting
        return messages.filter { message in
            guard message.kind != .deleted, !message.viewOnce, !message.isOnceNotice, state.covers(message) else { return true }
            if let lifetime = setting.lifetime { return message.time.addingTimeInterval(lifetime) > now }
            if setting == .afterViewing, message.isOwn, message.seen, message.kind == .text { return false }
            if setting == .afterViewing, !message.isOwn, let viewedUpTo { return message.time > viewedUpTo }
            return true
        }
    }

    /// The words under a message that will disappear, or nil when it won't. Only what's true: a timed
    /// message says how long is left here; "after viewing" says what it waits for.
    public static func marker(for message: ChatMessage, state: DisappearingState, now: Date) -> String? {
        guard message.kind != .deleted, !message.viewOnce, !message.isOnceNotice, state.covers(message) else { return nil }
        if let lifetime = state.setting.lifetime {
            let left = message.time.addingTimeInterval(lifetime).timeIntervalSince(now)
            guard left > 0 else { return "Disappearing now" }
            return "Disappears in \(duration(left))"
        }
        if state.setting == .afterViewing {
            return message.isOwn && message.seen ? "Read. Disappearing now" : "Disappears once read"
        }
        return nil
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded(.up))
        if minutes < 1 { return "under a minute" }
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        if hours < 24 { return minutes % 60 == 0 ? "\(hours) h" : "\(hours) h \(minutes % 60) min" }
        let days = hours / 24
        return days == 1 ? "1 day" : "\(days) days"
    }

    /// Your own messages due for redaction under the disappearing or open-once rules.
    public static func due(
        _ messages: [ChatMessage], state: DisappearingState, now: Date,
        isGroup: Bool = false, ownUserID: String? = nil
    ) -> [ChatMessage] {
        let setting = state.setting
        return messages.filter { message in
            guard message.isOwn, message.state == .sent, message.kind != .deleted, !message.isOnceNotice else { return false }
            if message.viewOnce {
                guard message.savedBy == nil, !message.onceGone else { return false }
                if now.timeIntervalSince(message.time) >= ViewOnce.expiryInterval { return true }
                guard !isGroup else { return false }
                let senderID = ownUserID ?? message.sender
                return message.onceRemovedFromChat || message.replayedBy.keys.contains { $0 != senderID }
            }
            guard state.covers(message) else { return false }
            if let lifetime = setting.lifetime { return message.time.addingTimeInterval(lifetime) <= now }
            return setting == .afterViewing && message.seen
        }
    }
}

/// Said wherever a group's name or photo is set or shown, because it's the one part of a group that
/// isn't end-to-end encrypted (owner, 2026-11-08: "allow group names and photos in messages").
public enum GroupLabels {
    public static let notEncrypted = "Group name and photo aren't end-to-end encrypted. Messages are."
    public static let photoOnServer = "The photo is kept on Totality's server without end-to-end encryption, so the server can see it."
}

/// A group's name, tidied. Nil when there's nothing left.
public enum GroupName {
    public static let longest = 60

    public static func clean(_ typed: String) -> String? {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .newlines).joined(separator: " ")
        guard !name.isEmpty else { return nil }
        return String(name.prefix(longest))
    }
}

/// Who may be in a one-to-one chat. Anyone in a chat can invite others, so an existing chat with a
/// person is only reused while it holds exactly the two of you, joined or invited.
public enum DirectChatRule {
    public static func isJustTheTwoOfYou(members: [String], own: String, other: String) -> Bool {
        Set(members) == [own, other] && members.count == 2
    }

    /// Of two chats with the same person, whether the first is the one to open: one with messages over an
    /// empty one, then the most recently used.
    public static func prefers(_ one: (hasMessages: Bool, used: Date), over other: (hasMessages: Bool, used: Date)) -> Bool {
        one.hasMessages == other.hasMessages ? one.used > other.used : one.hasMessages
    }

    /// The person a one-to-one chat is with, out of everyone who was ever in it, when there's just one.
    public static func onlyOther(in everyone: [String], own: String) -> String? {
        let others = Set(everyone).subtracting([own])
        return others.count == 1 ? others.first : nil
    }

    /// Anyone in a one-to-one chat besides you and the person it's with.
    public static func extraPeople(members: [String], own: String, other: String?) -> [String] {
        members.filter { $0 != own && $0 != other }
    }
}

/// Usernames typed for a group, separated by commas or spaces.
public enum GroupMembers {
    /// Up to 20 people, you included.
    public static let limit = 20

    public static func parse(_ typed: String, own: String) throws -> [String] {
        let parts = typed.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init).filter { !$0.isEmpty }
        var names: [String] = []
        for part in parts {
            guard let name = MessagesUsername.normalized(part) else { throw MessagesError.failed("“\(part)” isn't a Totality username.") }
            if name != own && !names.contains(name) { names.append(name) }
        }
        guard names.count >= 2 else { throw MessagesError.failed("A group needs at least two other people. For one person, start a chat.") }
        guard names.count < limit else { throw MessagesError.failed("A group can have up to \(limit) people, you included.") }
        return names
    }
}
