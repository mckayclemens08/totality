import Foundation
import TotalityCore

/// Someone in a group, with their role.
public struct GroupMember: Hashable, Sendable, Identifiable {
    public let username: String
    public let role: GroupRole
    public let isInvited: Bool

    public var id: String { username }

    public init(username: String, role: GroupRole, isInvited: Bool = false) {
        self.username = username
        self.role = role
        self.isInvited = isInvited
    }
}

/// One of a group's channels.
public struct GroupChannel: Hashable, Sendable, Identifiable {
    public let room: String
    public let name: String
    public let order: Int
    public var kind: ChannelKind = .text

    public var id: String { room }
}

/// A group as this device reads it from its room's history.
public struct Group: Hashable, Sendable, Identifiable {
    public let room: String
    public let name: String
    public let template: GroupTemplate
    public let showStatus: Bool
    /// Every channel the group lists, in order. Whether you're in each is separate.
    public let channels: [GroupChannel]
    public let members: [GroupMember]
    /// Channels the group took away. Their rooms still exist, so removing someone still cleans them up.
    public var retired: [GroupChannel] = []
    /// Some of the group room's posts couldn't be opened on this device, so its channel list may be short.
    public var hasUnreadable = false
    /// The channel list itself may be missing something: a gap no later snapshot covered.
    public var listingIncomplete = false
    public var adminTags = false

    public var id: String { room }

    public enum Binding: Equatable { case bound, notBound, unknown }

    /// Whether a channel room's history binds it to `group`. The channel must have been made by the group's
    /// owner (only the owner makes rooms, and nobody else is ever given the creator's level), and its first
    /// binding post from an admin or the owner must name this group: a channel belongs to one group for good.
    /// Unknown when posts before the first readable binding couldn't be opened.
    public static func binding(_ channel: SharedRoomHistory, to group: String, owner: String?, adminsOnly: Bool = false) -> Binding {
        guard channel.isEncrypted, let owner else { return .notBound }
        guard case .roles(let opening)? = channel.events.first else { return .notBound }
        let creators = Set(channel.groupOpening(opening).filter { $0.value >= GroupRole.owner.rawValue }.map { $0.key.lowercased() })
        guard creators == [owner.lowercased()] else { return .notBound }
        var levels: [String: Int] = [:]
        var unreadable = false
        for (index, event) in channel.events.enumerated() {
            switch event {
            case .roles(let now):
                levels = index == 0 ? channel.groupOpening(now) : now
            case .post(_, let sender, _, let body):
                guard (levels[sender] ?? 0) >= GroupRole.manageLevel, let post = GroupPost.decode(body), post.kind == .binding else { continue }
                if post.room == group && (post.channelKind == .adminWiki) == adminsOnly { return .bound }
                // A first binding naming some other group settles it, unless an earlier one couldn't be read.
                return unreadable ? .unknown : .notBound
            case .unreadable:
                unreadable = true
            }
        }
        // A binding older than what loaded can't be ruled out.
        return unreadable || !channel.reachedStart ? .unknown : .notBound
    }

    /// The group's owner: the one member at the creator's level.
    public var owner: String? { members.first { $0.role == .owner && !$0.isInvited }?.username }

    public func role(of username: String?) -> GroupRole? {
        guard let username else { return nil }
        return members.first { $0.username.lowercased() == username.lowercased() && !$0.isInvited }?.role
    }

    // Identify the accepted edit even when two editors sent identical names.
    var removedRooms: Set<String> = []
    var emptiedRooms: Set<String> = []
    var renameIDs: [String: UUID] = [:]

    /// Replays a group room's history. Posts count only from someone who was an admin or the owner when they
    /// sent them; anything else is ignored. Nil until a group post has come from one.
    public static func reading(_ history: SharedRoomHistory, room: String, knownRemoved: Set<String> = []) -> Group? {
        guard history.isEncrypted else { return nil }
        var levels: [String: Int] = [:]
        var header: GroupPost?
        var channels: [String: GroupChannel] = [:]
        var retired: [String: GroupChannel] = [:]
        var renameIDs: [String: UUID] = [:]
        var removed = Set<String>()
        var emptied = Set<String>()
        var unreadable = false
        // Sticky: a group with any gap is never trusted for deleting or removing.
        var sawGap = false
        for (index, event) in history.events.enumerated() {
            switch event {
            case .roles(let now):
                levels = index == 0 ? history.groupOpening(now) : now
            case .post(_, let sender, _, let body):
                guard (levels[sender] ?? 0) >= GroupRole.manageLevel, let post = GroupPost.decode(body) else { continue }
                switch post.kind {
                case .group:
                    header = post
                case .channel:
                    if let channelRoom = post.room, !removed.contains(channelRoom), let name = post.name, let order = post.order {
                        // Decoding requires canonical names. Resolve collisions in timeline order.
                        guard !channels.values.contains(where: {
                            $0.room != channelRoom && $0.kind == post.channelKind && $0.name == name
                        }) else { continue }
                        renameIDs[channelRoom] = post.renameID
                        channels[channelRoom] = GroupChannel(room: channelRoom, name: name, order: order, kind: post.channelKind)
                    }
                case .channelRemoved:
                    // Deleting a channel is the owner's alone; an admin's removal post is ignored.
                    guard let id = post.room, (levels[sender] ?? 0) >= GroupRole.owner.rawValue else { continue }
                    removed.insert(id)
                    renameIDs[id] = nil
                    if let gone = channels.removeValue(forKey: id) { retired[id] = gone }
                case .channelEmptied:
                    if let id = post.room, removed.contains(id), (levels[sender] ?? 0) >= GroupRole.owner.rawValue {
                        emptied.insert(id)
                    }
                case .binding:
                    continue
                case .snapshot:
                    if header == nil { header = post }
                    // Snapshots come from an admin who could read the whole history, so after a gap
                    // this device couldn't read, the latest one stands in for everything before it.
                    let fromOwner = (levels[sender] ?? 0) >= GroupRole.owner.rawValue
                    if unreadable {
                        channels.removeAll()
                        renameIDs.removeAll()
                        unreadable = false
                    }
                    for entry in post.entries ?? [] {
                        let id = entry.room
                        let channel = GroupChannel(room: id, name: entry.name, order: entry.order, kind: entry.channelKind)
                        if removed.contains(id) || (entry.retired && fromOwner) {
                            removed.insert(id)
                            renameIDs[id] = nil
                            retired[id] = retired[id] ?? channels.removeValue(forKey: id) ?? channel
                        } else if entry.retired {
                            // Only the owner can retire a channel. An admin's listing just leaves it out.
                            continue
                        } else if channels[id] == nil {
                            channels[id] = channel
                        }
                    }
                }
            case .unreadable(_, let sender, _):
                // A missing management post could have removed any listed room.
                // A snapshot carries no proof that it includes that change.
                if levels[sender] == nil || (levels[sender] ?? 0) >= GroupRole.manageLevel {
                    unreadable = true
                    sawGap = true
                    channels.removeAll()
                    renameIDs.removeAll()
                }
            }
        }
        removed.formUnion(knownRemoved)
        for id in knownRemoved {
            if let old = channels.removeValue(forKey: id) { retired[id] = old }
            renameIDs[id] = nil
        }
        guard let header, let name = header.name, let template = header.template else { return nil }
        let members = history.members.compactMap { member -> GroupMember? in
            let level = levels[member.username] ?? member.level
            return GroupMember(username: member.username, role: GroupRole(level: level) ?? .guest, isInvited: member.isInvited)
        }
        .sorted { ($0.role, $1.username) > ($1.role, $0.username) }
        var group = Group(
            room: room, name: name, template: template, showStatus: header.showStatus ?? false,
            channels: channels.values.sorted { ($0.order, $0.name) < ($1.order, $1.name) }, members: members
        )
        group.removedRooms = removed
        group.emptiedRooms = emptied
        group.renameIDs = renameIDs
        group.adminTags = header.adminTags ?? false
        group.hasUnreadable = sawGap
        group.listingIncomplete = unreadable
        group.retired = retired.values.sorted { $0.name < $1.name }
        return group
    }
}

private extension SharedRoomHistory {
    func groupOpening(_ levels: [String: Int]) -> [String: Int] {
        if let openingCreators { return openingCreators }
        return reachedStart ? levels : levels.filter { $0.value >= GroupRole.owner.rawValue }
    }
}
