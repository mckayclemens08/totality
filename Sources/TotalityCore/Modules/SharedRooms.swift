import Foundation

/// What someone may do in a shared room. It is the room's power level, which the Matrix server enforces
/// for membership and roles, and which every device checks again before it applies a change.
public enum SharedRole: Int, Codable, Sendable, Comparable, CaseIterable {
    /// Reads and comments.
    case viewer = 0
    /// Adds, ticks off, edits, assigns and comments.
    case editor = 50
    /// Everything an editor can, plus inviting, changing roles and removing people. There is one.
    case owner = 100

    /// The role a power level gives. Anything between two roles rounds down.
    public init(powerLevel: Int) {
        if powerLevel >= SharedRole.owner.rawValue {
            self = .owner
        } else if powerLevel >= SharedRole.editor.rawValue {
            self = .editor
        } else {
            self = .viewer
        }
    }

    public static func < (a: SharedRole, b: SharedRole) -> Bool { a.rawValue < b.rawValue }

    public var canEdit: Bool { self >= .editor }

    public var name: String {
        switch self {
        case .viewer: "Can view"
        case .editor: "Can edit"
        case .owner: "Owner"
        }
    }
}

/// Someone in a shared room, or invited to it.
public struct SharedRoomMember: Hashable, Sendable, Identifiable {
    /// Their Totality handle, without the @.
    public let username: String
    public let role: SharedRole
    /// Their exact power level. Groups use levels between the shared roles (Admin 75, Guest 10).
    public let level: Int
    /// Invited and not joined yet.
    public let isInvited: Bool

    public var id: String { username }

    public init(username: String, role: SharedRole, isInvited: Bool = false) {
        self.init(username: username, role: role, level: role.rawValue, isInvited: isInvited)
    }

    public init(username: String, level: Int, isInvited: Bool = false) {
        self.init(username: username, role: SharedRole(powerLevel: level), level: level, isInvited: isInvited)
    }

    private init(username: String, role: SharedRole, level: Int, isInvited: Bool) {
        self.username = username
        self.role = role
        self.level = level
        self.isInvited = isInvited
    }
}

/// An invitation to a shared room that hasn't been answered.
public struct SharedRoomInvite: Hashable, Sendable, Identifiable {
    public let room: String
    /// Who sent it, by handle, when the server says.
    public let inviter: String?
    public let date: Date?

    public var id: String { room }

    public init(room: String, inviter: String?, date: Date?) {
        self.room = room
        self.inviter = inviter
        self.date = date
    }
}

/// One thing in a shared room's history, oldest first. The body was opened on this device: it travels
/// end-to-end encrypted inside the room.
public enum SharedRoomEvent: Equatable, Sendable {
    /// A module's own message. `sender` is the handle the server and the room's encryption vouch for, never
    /// one written inside the body.
    case post(id: String, sender: String, date: Date, body: String)
    /// Everyone's power level by handle, as of this point in the history.
    case roles([String: Int])
    /// A post this device couldn't open, such as one sent before it joined.
    case unreadable(id: String, sender: String, date: Date)
}

/// A post someone deleted from a room. What it said is gone, but not that there was one.
public struct SharedRoomRemoval: Equatable, Sendable {
    public let id: String
    /// Who had sent it, and when.
    public let sender: String
    public let date: Date

    public init(id: String, sender: String, date: Date) {
        self.id = id
        self.sender = sender
        self.date = date
    }
}

/// Full `m.room.power_levels` snapshot replayed in a room's history to detect out-of-band tampering.
public struct RoomPowerSettings: Equatable, Sendable {
    public var usersDefault: Int
    public var eventsDefault: Int
    public var stateDefault: Int
    public var invite: Int
    public var kick: Int
    public var ban: Int
    public var redact: Int
    public var users: [String: Int]
    public var events: [String: Int]
    public var sender: String?

    public init(
        usersDefault: Int = 0,
        eventsDefault: Int = 25,
        stateDefault: Int = 75,
        invite: Int = 75,
        kick: Int = 75,
        ban: Int = 75,
        redact: Int = 75,
        users: [String: Int] = [:],
        events: [String: Int] = [:],
        sender: String? = nil
    ) {
        self.usersDefault = usersDefault
        self.eventsDefault = eventsDefault
        self.stateDefault = stateDefault
        self.invite = invite
        self.kick = kick
        self.ban = ban
        self.redact = redact
        self.users = users
        self.events = events
        self.sender = sender
    }
}

/// A shared room as this device has it now.
public struct SharedRoomHistory: Equatable, Sendable {
    public let events: [SharedRoomEvent]
    public let members: [SharedRoomMember]
    /// Checked on this device before the history was read. A room that isn't is never read.
    public let isEncrypted: Bool
    /// Whether the history reached the room's first event. A long room's oldest part may not load.
    public var reachedStart = true
    /// When present, the first roles event is synthetic. Only creators have known
    /// authority before the first actual power-level event.
    public private(set) var openingCreators: [String: Int]?
    /// Inner `msgtype` per remote post event ID when read from wire history.
    public var messageTypes: [String: String] = [:]
    /// Full `m.room.power_levels` history in timeline order, when available.
    public var powerSettingsHistory: [RoomPowerSettings] = []
    /// True when `join_rules`, `history_visibility`, `m.room.name`, or `m.room.topic` changed after creation
    /// or violates expected pinned values.
    public var touchedPinnedState = false
    /// Posts deleted since, for anything that mustn't be undone by deleting a post.
    public var removals: [SharedRoomRemoval] = []

    public init(events: [SharedRoomEvent], members: [SharedRoomMember], isEncrypted: Bool) {
        self.events = events
        self.members = members
        self.isEncrypted = isEncrypted
    }
}

extension SharedRoomHistory {
    /// A room's history as a device replays it: `timeline` is what its timeline gave, oldest first.
    ///
    /// The room's creators hold the owner's level from its first event on. In room version 12, which
    /// Totality's server makes, they're never listed in the power levels, so every `.roles` gets them added,
    /// and the history opens with them, so the owner's first posts count even when the room's first power
    /// levels never reach the timeline. When the oldest part didn't load, or no power levels came at all,
    /// it opens with everyone's roles as they are now instead, rather than drop every post.
    public static func reading(
        timeline: [SharedRoomEvent], creators: [String], members: [SharedRoomMember], reachedStart: Bool, isEncrypted: Bool = true,
        messageTypes: [String: String] = [:], powerSettingsHistory: [RoomPowerSettings] = [], touchedPinnedState: Bool = false,
        removals: [SharedRoomRemoval] = []
    ) -> SharedRoomHistory {
        let creatorLevels = Dictionary(creators.map { ($0, SharedRole.owner.rawValue) }, uniquingKeysWith: { first, _ in first })
        func withCreators(_ levels: [String: Int]) -> [String: Int] {
            levels.merging(creatorLevels) { listed, _ in listed }
        }
        let sawRoles = timeline.contains { if case .roles = $0 { true } else { false } }
        var opening = creatorLevels
        if !reachedStart || !sawRoles {
            opening = withCreators(Dictionary(members.map { ($0.username, $0.level) }, uniquingKeysWith: max))
        }
        let events: [SharedRoomEvent] = [.roles(opening)] + timeline.map {
            if case .roles(let levels) = $0 { return .roles(withCreators(levels)) }
            return $0
        }
        var history = SharedRoomHistory(events: events, members: members, isEncrypted: isEncrypted)
        history.openingCreators = creatorLevels
        history.reachedStart = reachedStart
        history.messageTypes = messageTypes
        history.powerSettingsHistory = powerSettingsHistory
        history.touchedPinnedState = touchedPinnedState
        history.removals = removals
        return history
    }

    /// The same history with levels this device counts for less than the room says.
    public func judged(events: [SharedRoomEvent], members: [SharedRoomMember], powerSettingsHistory: [RoomPowerSettings]) -> SharedRoomHistory {
        var history = SharedRoomHistory(events: events, members: members, isEncrypted: isEncrypted)
        history.openingCreators = openingCreators
        history.reachedStart = reachedStart
        history.messageTypes = messageTypes
        history.powerSettingsHistory = powerSettingsHistory
        history.touchedPinnedState = touchedPinnedState
        history.removals = removals
        return history
    }
}

public enum SharedRoomError: Error, Equatable, Sendable {
    case unavailable(String)
    case noSuchPerson(String)
    case notEncrypted
    case deliveryUnknown
    case notAllowed
    case failed(String)

    /// The message store is closed, as it is while Totality is in the background.
    public static let stillOpening = Self.unavailable("Messages is still opening. Try again.")

    /// Whoever made something shared can't come back with less than full control over it.
    public static func creatorLeft(_ name: String) -> Self {
        .failed("@\(name) made this, so they’d come back with full control of it. Share a copy with them instead.")
    }

    public var message: String {
        switch self {
        case .unavailable(let reason): reason
        case .noSuchPerson(let name): "There's no one called @\(name)."
        case .deliveryUnknown: "The connection dropped before delivery could be confirmed."
        case .notEncrypted: "That list isn't end-to-end encrypted, so Tasks won't open it."
        case .notAllowed: "Only the owner can do that."
        case .failed(let reason): reason
        }
    }
}

/// End-to-end encrypted rooms that a module keeps shared content in, such as a shared task list. Messages
/// carries them over Matrix, and the app hands one to a module that shares, so the module never imports
/// Messages. Each room is end-to-end encrypted; who is in it, and when they post, is visible to the server.
/// Rooms made through this are kept out of Messages' chat list.
@MainActor
public protocol SharedRooms: AnyObject {
    /// Why nothing can be shared right now, or nil when it can.
    var unavailableReason: String? { get }
    /// The signed-in person's handle, once connected.
    var ownUsername: String? { get async }
    /// Shared rooms this person has joined.
    func rooms() async throws -> [String]
    /// Current membership from the device's room state, or nil if that state is unavailable.
    func localMembership(in room: String, for username: String) -> Bool?
    /// Invitations waiting for an answer.
    func invites() async throws -> [SharedRoomInvite]
    /// Makes a new end-to-end encrypted room with you as its owner, and invites each person with their role.
    func create(inviting people: [String: SharedRole]) async throws -> String
    /// Owner only.
    func invite(_ username: String, as role: SharedRole, to room: String) async throws
    /// Owner only. Making someone the owner hands it over: they get the owner's level and you become an editor.
    func setRole(_ role: SharedRole, for username: String, in room: String) async throws
    /// Owner only. They stop getting anything new.
    func remove(_ username: String, from room: String) async throws
    /// Joins, then leaves again if the room isn't end-to-end encrypted.
    func accept(_ room: String) async throws
    /// Quiet: the inviter isn't told.
    func decline(_ room: String) async throws
    func leave(_ room: String) async throws
    /// Everything this device can read of the room, in order. Refuses a room that isn't encrypted.
    func history(of room: String) async throws -> SharedRoomHistory
    /// Reads history for a current-access decision. Transports with an offline fallback must bypass it.
    func historyForAccessCheck(of room: String) async throws -> SharedRoomHistory
    /// Sends a module message into the room, encrypted on this device.
    func post(_ body: String, to room: String) async throws
    /// Puts bytes this device already sealed on the server, and says where. Never call it with anything readable.
    func storeSealed(_ bytes: Data) async throws -> String
    /// Brings back what `storeSealed` put there, still sealed. Refuses an address that isn't Totality's own.
    func fetchSealed(_ location: String) async throws -> Data
    /// Handles of the people you have one-to-one chats with, for picking someone to share with.
    func chatPartners() async -> [String]
    /// Sends a plain chat message to someone, in your encrypted chat with them.
    func message(_ text: String, to username: String) async throws
}

public extension SharedRooms {
    func localMembership(in room: String, for username: String) -> Bool? { nil }
    func storeSealed(_ bytes: Data) async throws -> String { throw SharedRoomError.failed("Photos can't be sent here.") }
    func fetchSealed(_ location: String) async throws -> Data { throw SharedRoomError.failed("Photos can't be opened here.") }

    func historyForAccessCheck(of room: String) async throws -> SharedRoomHistory {
        try await history(of: room)
    }

    /// Current joined access comes from the transport. An invitation alone never opens content.
    func historyForLinkedItem(in room: String) async throws -> (SharedRoomHistory, SharedRoomMember) {
        guard let username = await ownUsername else { throw SharedRoomError.notAllowed }
        let history = try await historyForAccessCheck(of: room)
        try Task.checkCancellation()
        guard history.isEncrypted, localMembership(in: room, for: username) != false,
              let member = history.members.first(where: { $0.username == username && !$0.isInvited }) else {
            throw SharedRoomError.notAllowed
        }
        return (history, member)
    }
}

/// How a module's rooms are told apart from chats and from each other's. The room's name and topic aren't
/// end-to-end encrypted, so they are fixed words that say only which module the room is for, never what's in it.
public struct RoomMarker: Hashable, Sendable {
    public let name: String
    public let topic: String
    /// The message type a module's posts go out as, inside `m.room.message`, so they're encrypted like a chat message.
    public let messageType: String

    public init(name: String, topic: String, messageType: String) {
        self.name = name
        self.topic = topic
        self.messageType = messageType
    }

    /// Whether a room is this module's. The name alone is enough, since an invite may not carry the topic.
    public func matches(name: String?, topic: String?) -> Bool {
        name == self.name || topic == self.topic
    }
}

/// How a shared room is told apart from a chat. The room's name and topic aren't end-to-end encrypted, so
/// they are fixed words that say only that it's a shared list, never which one: the list's own name
/// travels inside the encrypted room.
public enum SharedRoomMarker {
    /// Tasks' shared lists (issue 123, step 6).
    public static let tasks = RoomMarker(name: "Totality shared list", topic: "app.totality.tasks.v1", messageType: "app.totality.tasks")
    /// Social's Friends and Close-friends posts (issue 149). Which audience a room is for travels inside it.
    public static let social = RoomMarker(name: "Totality posts", topic: "app.totality.social.v1", messageType: "app.totality.social")
    /// The Reader's shared docs (issue 228). The doc's title and text travel inside the encrypted room.
    public static let reader = RoomMarker(name: "Totality shared doc", topic: "app.totality.reader.v1", messageType: "app.totality.reader")
    /// Every module's marker, so Messages can leave all of them out of its chats.
    /// A group's own room: its name, settings and channel list, in encrypted posts.
    public static let group = RoomMarker(name: "Totality group", topic: "app.totality.groups.v1", messageType: "app.totality.groups")
    /// One of a group's channels: an encrypted chat whose name lives in the group room.
    public static let groupChannel = RoomMarker(name: "Totality group channel", topic: "app.totality.groups.channel.v1", messageType: "app.totality.groups.channel")
    /// One of a group's docs or task lists: encrypted, with its title and content inside the room.
    public static let groupDoc = RoomMarker(name: "Totality group doc", topic: "app.totality.groups.doc.v1", messageType: "app.totality.groups.doc")
    /// A post nobody should be alerted about: it keeps a group's own settings and lists in step, or says someone became
    /// busy, free or started focusing.
    public static func isBackground(type: String, body: String) -> Bool {
        struct Post: Decodable { let kind: String }
        return type == group.messageType
            && (try? JSONDecoder().decode(Post.self, from: Data(body.utf8))).map { backgroundKinds.contains($0.kind) } == true
    }

    private static let backgroundKinds: Set = [
        "availability", "group", "channel", "doc", "channelRemoved", "channelEmptied", "binding", "snapshot",
        "contentSnapshot", "role", "roleRemoved", "roleException", "roleAssigned", "memberLowered", "rolesAsked", "supports",
        "rolesSettled", "channelRequest", "channelRequestDone", "memberInvited", "memberRemoved", "memberAdded", "articles",
    ]

    /// A room that never holds a chat message, only what a module keeps in step: a group's own room, a doc, a list, or
    /// Friends posts. The push can't tell what a post is, so one from these would say "New message" with nothing to open.
    public static func hasNoMessages(name: String?, topic: String?) -> Bool {
        !groupChannel.matches(name: name, topic: topic) && isSharedRoom(name: name, topic: topic)
    }

    /// Distinct inner msgtype for comments inside a group doc room.
    public static let groupDocComment = "app.totality.groups.doc.comment"
    public static let all = [tasks, social, reader, group, groupChannel, groupDoc]

    public static var name: String { tasks.name }
    public static var topic: String { tasks.topic }
    public static var messageType: String { tasks.messageType }

    /// A room Messages leaves out of its chats and requests: any module's shared room.
    public static func isSharedRoom(name: String?, topic: String?) -> Bool {
        all.contains { $0.matches(name: name, topic: topic) }
    }
}
