import Foundation
import TotalityCore

/// The end-to-end encrypted rooms a group lives in, carried over Matrix by the app, so Groups never imports
/// Messages. A group is one room holding its name, settings and channel list in encrypted posts, plus one
/// room per channel. The server sees the rooms, who is in each with which power level, and when things are
/// sent; never a name or a message. Both kinds of room are kept out of Messages' chat list.
@MainActor
public protocol GroupRooms: AnyObject {
    /// Why groups can't be reached right now, or nil when they can.
    var unavailableReason: String? { get }
    /// The signed-in person's handle, once connected.
    var ownUsername: String? { get async }
    /// Group rooms this person has joined.
    func groups() async throws -> [String]
    /// Group rooms this person is invited to.
    func invites() async throws -> [SharedRoomInvite]
    /// Only the signed-in invitee's explicit power level, without opening room history. Usually nil: the server
    /// leaves power levels out of what an invitation shows, so never require it.
    func invitedRole(for invite: SharedRoomInvite) async -> GroupRole?
    /// Makes a new encrypted room of the kind given, with you as its creator and everyone listed at their
    /// level in its first power levels.
    /// Once allocated, always return the ID, even if local sync times out or is cancelled.
    func allocate(_ kind: GroupRoomKind, inviting people: [String: Int]) async throws -> GroupRoomAllocation
    /// Makes the empty room that follows `old` when a group is handed over: its settings, these levels and nobody
    /// invited. The new room names the old one and the handover, so a phone that stopped here finds it again. The server
    /// can read both. `redact` is what deleting others' posts takes there, when it isn't what `old` asks now.
    func allocate(_ kind: GroupRoomKind, following old: String, handover: UUID, levels: [String: Int], redact: Int?) async throws -> GroupRoomAllocation
    /// What a room, or an invitation to one, says it follows. Nil when it doesn't show all of it.
    func successor(_ room: String) async -> GroupSuccessor?
    /// Tells the server who accepted this handover, so it doesn't count the invitations into the rooms that follow.
    /// It runs out by itself. Owner only: the server looks at who said it.
    func allowMove(by heir: String, handover: UUID, until: Date, in room: String) async throws
    func endMove(in room: String) async throws
    /// This device's own ID, which no other device has.
    var deviceID: String? { get async }
    /// The old room a joined room says it follows. Whoever made the room says so, which proves nothing by itself.
    /// Nil only when the room is known to follow none. Throws when this phone can't tell yet.
    func predecessor(of room: String) async throws -> String?
    /// Rooms this account made, and is in, to follow one of these.
    func successors(of old: Set<String>) async throws -> [String: [String]]
    /// Invites someone from an old room to the one following it, and tells a refusal from a limit.
    func bringAlong(_ username: String, to room: String) async throws -> GroupBringAlong
    /// Gives someone a level, then invites them. They never hold more than given. Only a doc room's maker can change
    /// its levels, so an admin's invitation to one leaves theirs as it is, and is refused if that's more than given.
    func invite(_ username: String, level: Int, to room: String) async throws
    func setLevel(_ level: Int, for username: String, in room: String) async throws
    /// Who's in a room and its rules, both straight from the server. Fails closed offline.
    func power(of room: String) async throws -> GroupRoomPower
    /// Changes several levels and rules in one event, so a room is never left half changed.
    func change(_ change: RoomLevelChange, in room: String) async throws
    /// Invites someone without giving them a level, for a sender the room lets invite but not change levels.
    func inviteOnly(_ username: String, to room: String) async throws
    func remove(_ username: String, from room: String) async throws
    /// Joins a room you're invited to. Fails, leaving it, if the room isn't end-to-end encrypted.
    func accept(_ room: String) async throws
    func leave(_ room: String) async throws
    /// Restrict joins, invites and ordinary events before revoking membership.
    func lockChannel(_ room: String) async throws
    func forget(_ room: String) async throws
    /// Fresh joined and invited users, including anyone outside the group roster.
    func channelOccupants(_ room: String) async throws -> Set<String>
    /// Your membership of a room, from this device's state. Nil when the device doesn't know the room.
    func membership(in room: String) -> GroupMembership?
    /// The local account's departure event, if the device knows who sent it.
    func membershipChange(in room: String) async -> GroupMembershipChange?
    /// Channel rooms this person is invited to, with who invited them.
    func channelInvites() async throws -> [SharedRoomInvite]
    /// Group doc rooms this person is invited to, with who invited them.
    func docInvites() async throws -> [SharedRoomInvite]
    /// Who invited you to a room, by handle, when the server says.
    func inviter(of room: String) async -> String?
    /// Whether a room is a group channel room, from its fixed marker. Nil when the room couldn't be looked at.
    func isChannelRoom(_ room: String) async -> Bool?
    /// Whether a room is a group doc room, from its fixed marker. Nil when the room couldn't be looked at.
    func isDocRoom(_ room: String) async -> Bool?
    /// Everyone in a room by handle, joined or invited.
    func members(of room: String) async throws -> [SharedRoomMember]
    /// Fresh joined and invited members with current server power levels. Fails closed offline.
    func freshMembers(of room: String) async throws -> [SharedRoomMember]
    /// A room's history, oldest first, opened on this device.
    func history(of room: String) async throws -> SharedRoomHistory
    /// Network-only room history for access decisions. Fails closed offline.
    func historyForAccessCheck(of room: String) async throws -> SharedRoomHistory
    /// Server history only. An offline cache cannot establish that a send failed.
    func publicationHistory(of room: String) async throws -> SharedRoomHistory
    func post(_ body: String, to room: String) async throws
    /// Sends an encrypted post with an explicit inner `msgtype` (e.g. doc mutations or doc comments).
    func post(_ body: String, msgtype: String, to room: String) async throws
    /// Forces a fresh outbound Megolm session after membership changes.
    func rotateSession(in room: String) async throws
    func redact(_ event: String, in room: String) async throws
    /// Unread messages in each room, from this device's state.
    func unreadCounts(_ rooms: [String]) async -> [String: Int]
    /// Current Matrix access token for management actions that prove admin authority through Edge/guard.
    var inviteAccessToken: String? { get async }
    /// Invites an applicant MXID to the exact group room only using a guard receipt and zero power level.
    /// Returns the authoritative `m.room.member` invite `$eventId`.
    func inviteViaLink(_ mxid: String, to room: String, receipt: String, linkId: String, requestId: String) async throws -> String
    /// Reads authoritative membership and effective power state for `mxid` in `room`.
    func roomMemberState(for mxid: String, in room: String) async throws -> GroupRoomMemberState?
    /// The ID of someone's latest membership event in a room, by handle, whatever it says. Nil if they never had
    /// one. Straight from the server.
    func lastMembershipEvent(of username: String, in room: String) async throws -> String?
    /// Confirms an incoming Matrix invite matches the group room marker and the sender it was shown with.
    func isGroupInvite(for invite: SharedRoomInvite) async -> Bool
    /// Whether `room` is encrypted.
    func isRoomEncrypted(_ room: String) async -> Bool
    /// Uploads already-encrypted ciphertext bytes from `file`, returning an opaque reference.
    func uploadEncryptedBlob(_ file: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> String
    /// Downloads encrypted ciphertext bytes previously uploaded at `location`.
    func downloadEncryptedBlob(from location: String) async throws -> Data
    func privateEvents(in group: Group) async -> [SharedRoomEvent]
    /// Sends a message inside an encrypted one-to-one or small-group Messages room containing only the
    /// sender and `recipients`. Never posts to a group room or group calendar.
    func sendPrivateMessage(_ text: String, to recipients: [String], title: String?) async throws
}

/// Authoritative server-side member and power state for link processing and recovery.
public struct GroupRoomMemberState: Sendable, Equatable {
    public let membership: String
    public let sender: String?
    public let eventId: String?
    public let powerLevel: Int
    /// The membership event this one took the place of: for someone who joined, the invitation they accepted.
    public let previousEventId: String?
    /// What they were before it, `invite` for someone who has only just joined.
    public let previousMembership: String?

    public init(membership: String, sender: String?, eventId: String?, powerLevel: Int, previousEventId: String? = nil,
                previousMembership: String? = nil) {
        self.membership = membership
        self.sender = sender
        self.eventId = eventId
        self.powerLevel = powerLevel
        self.previousEventId = previousEventId
        self.previousMembership = previousMembership
    }
}

public struct GroupRoomPower: Sendable {
    public let members: [SharedRoomMember]
    public let rules: RoomPowerSettings

    public init(members: [SharedRoomMember], rules: RoomPowerSettings) {
        self.members = members
        self.rules = rules
    }
}

/// A room made to follow another in a handover, as the server has it.
public struct GroupSuccessor: Equatable, Sendable {
    /// The one person who made it.
    public let maker: String
    public let old: String
    public let handover: UUID
    public let isEncrypted: Bool
    /// It carries the mark of a group's own room.
    public let isGroup: Bool

    public init(maker: String, old: String, handover: UUID, isEncrypted: Bool, isGroup: Bool) {
        self.maker = maker
        self.old = old
        self.handover = handover
        self.isEncrypted = isEncrypted
        self.isGroup = isGroup
    }
}

public enum GroupBringAlong: Sendable {
    case invited
    /// Their settings, or a block, don't let this account invite them.
    case refused
    /// Too many invitations for now.
    case later
}

public enum GroupRoomKind: Sendable {
    case group, channel, doc
}

public enum GroupMembership: Sendable {
    case joined, invited, left
}

public enum GroupMembershipChange: Sendable {
    case kicked(by: String, eventID: String)
    case banned(by: String, eventID: String)
    case ownLeave
}

extension GroupMembershipChange {
    /// A withdrawn invitation and an unban can also be leaves sent by someone else.
    public static func departure(from data: Data, room: String, user: String, eventID: String,
                                 sender: String, membership: String) -> Self? {
        struct Content: Decodable { let membership: String }
        struct Unsigned: Decodable { let prev_content: Content }
        struct Event: Decodable {
            let type, room_id, state_key, event_id, sender: String
            let content: Content
            let unsigned: Unsigned
        }
        guard !eventID.isEmpty, !sender.isEmpty, sender != user,
              let event = try? JSONDecoder().decode(Event.self, from: data),
              event.type == "m.room.member", event.room_id == room, event.state_key == user,
              event.event_id == eventID, event.sender == sender, event.content.membership == membership,
              event.unsigned.prev_content.membership == "join" else { return nil }
        switch membership {
        case "leave": return .kicked(by: sender, eventID: eventID)
        case "ban": return .banned(by: sender, eventID: eventID)
        default: return nil
        }
    }
}

public struct GroupRoomAllocation: Sendable {
    public let id: String
    public let arrived: Bool

    public init(id: String, arrived: Bool) {
        self.id = id
        self.arrived = arrived
    }

    func requireArrival() throws {
        guard arrived else { throw SharedRoomError.failed("The new room hasn't arrived yet. Try again.") }
    }
}

extension GroupRooms {
    func create(_ kind: GroupRoomKind, inviting people: [String: Int]) async throws -> String {
        let allocation = try await allocate(kind, inviting: people)
        try allocation.requireArrival()
        return allocation.id
    }

    public var inviteAccessToken: String? { get async { nil } }

    public func inviteViaLink(_ mxid: String, to room: String, receipt: String, linkId: String, requestId: String) async throws -> String {
        throw SharedRoomError.notAllowed
    }

    public func roomMemberState(for mxid: String, in room: String) async throws -> GroupRoomMemberState? {
        nil
    }

    public func isRoomEncrypted(_ room: String) async -> Bool {
        true
    }

    public func uploadEncryptedBlob(_ file: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> String {
        throw SharedRoomError.failed("Encrypted file uploads aren’t available right now.")
    }

    public func downloadEncryptedBlob(from location: String) async throws -> Data {
        throw SharedRoomError.failed("Encrypted file downloads aren’t available right now.")
    }

    public func privateEvents(in group: Group) async -> [SharedRoomEvent] { [] }

    public func sendPrivateMessage(_ text: String, to recipients: [String], title: String?) async throws {
        throw SharedRoomError.unavailable("Private messages aren’t available right now.")
    }
}

public enum ChannelLock {
    public static func powerLevels(_ data: Data) throws -> Data {
        guard var levels = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SharedRoomError.notAllowed
        }
        let owner = GroupRole.owner.rawValue
        levels["invite"] = owner
        levels["events_default"] = owner
        // Admins must not be able to reopen joins or rewrite the lock.
        var events = levels["events"] as? [String: Any] ?? [:]
        events["m.room.join_rules"] = owner
        events["m.room.power_levels"] = owner
        levels["events"] = events
        return try JSONSerialization.data(withJSONObject: levels)
    }
}
