import Foundation
import TotalityCore

public enum ChannelKind: String, Codable, Sendable {
    case text, forum, calendar, wiki, adminWiki, voice, doc
}

private extension KeyedDecodingContainer {
    /// Channels made before tabs were all text channels.
    func decode(_ type: ChannelKind.Type, forKey key: Key) throws -> ChannelKind {
        try decodeIfPresent(type, forKey: key) ?? .text
    }
}

/// One encrypted post in a group's room. Only posts from an admin or the owner, at the time they were sent,
/// count; anything else is ignored by every device.
public struct GroupPost: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// The group's name and settings. The latest one wins.
        case group
        /// A channel's room, name and place. The latest one about a room wins.
        case channel
        /// A doc room or unclaimed doc pool room. Never carries a title or name.
        case doc
        /// A channel or doc taken away.
        case channelRemoved
        /// Owner verified the retired room had no other joined or invited users.
        case channelEmptied
        /// Posted in a channel's own room: which group it belongs to. A channel is shown only when the
        /// group lists it and the channel names that group, so nobody can list some other room as a channel.
        case binding
        /// Everything at once: name, settings, every channel and every retired one. Posted after each
        /// invite, so someone who joined later, and can't open what came before, still has the whole group.
        /// It fills in only what a device doesn't already know.
        case snapshot
        /// A custom role, made or changed. Apps from before custom roles skip these and the ones below.
        case role
        case roleRemoved
        /// One role's access to one channel, so a channel being added never sends back an older copy of the role.
        case roleException
        /// Which custom role someone has, or none.
        case roleAssigned
        /// Someone is on their way from a custom role to Guest. It ends when the server has them as one.
        case memberLowered
        /// An admin opened the roles page and asks which phones understand roles, and an answer.
        case rolesAsked
        case supports
        /// Rooms an admin's phone found just as the roles say, and as of which change to them.
        case rolesSettled
        /// A channel for the owner's phone to make, and one it won't.
        case channelRequest
        case channelRequestDone
        /// Someone with a custom role asks for a person to be invited, or removed one. An admin's phone does the
        /// rest and posts the same when it's finished.
        case memberInvited
        case memberRemoved
        /// An admin's phone is about to invite the person asked for, with the role they get.
        case memberAdded
        /// The group's page on the server, which its articles go out under, or none. Counts only from the owner. Apps
        /// from before groups could publish skip it.
        case articles
        /// Owner only: the encrypted room where invite links' secrets reach the admins. Older apps skip it.
        case linksRoom
    }

    /// One channel in a snapshot.
    public struct Entry: Codable, Equatable, Sendable {
        public var room: String
        public var name: String
        public var order: Int
        public var retired: Bool
        public var channelKind: ChannelKind = .text
    }

    /// One doc or pool room in a snapshot. Never holds a title or name.
    public struct DocEntry: Codable, Equatable, Sendable {
        public var room: String
        public var docKind: GroupDocKind?
        public var restricted: Bool
        public var pool: Bool
        public var order: Int
        public var retired: Bool
        public var docID: UUID?

        public init(
            room: String,
            docKind: GroupDocKind? = nil,
            restricted: Bool = false,
            pool: Bool = false,
            order: Int,
            retired: Bool = false,
            docID: UUID? = nil
        ) {
            self.room = room
            self.docKind = docKind
            self.restricted = restricted
            self.pool = pool
            self.order = order
            self.retired = retired
            self.docID = docID
        }
    }

    public var v = 1
    public var kind: Kind
    public var name: String?
    public var template: GroupTemplate?
    public var showStatus: Bool?
    public var room: String?
    public var order: Int?
    public var entries: [Entry]?
    public var channelKind: ChannelKind = .text
    public var adminTags: Bool?
    public var docKind: GroupDocKind?
    public var restricted: Bool?
    public var docDefault: GroupDocAccess?
    public var pool: Bool?
    public var docID: UUID?
    public var docs: [DocEntry]?
    /// Decision A2 (X11): whether the group exposes its public summary card (name, picture, description, member count).
    public var isPublic: Bool?
    public var summary: String?
    var renameID: UUID?
    var role: GroupCustomRole?
    var roleID: UUID?
    var roles: GroupRoles?
    /// In a snapshot: its sender couldn't read all of the group's roles, so leaving them out doesn't mean there are none.
    var rolesUnknown: Bool?
    var username: String?
    var features: [String]?
    var requestID: UUID?
    /// A requested channel's access, by role ID.
    var roleAccess: [String: RoleChannelAccess]?
    /// How many times the role had been changed when its sender changed it.
    var version: Int?
    var channelAccess: RoleChannelAccess?
    var joinAs: RoleJoin?
    /// The person's last membership event in the group's room before they're invited.
    var before: String?
    var revision: Int?
    var settled: [String]?
    /// The group's page and the key that shows it's this group's. Only the owner's word counts, in a snapshot too.
    var articles: GroupPageRef?
    /// Who was in the group and hadn't been told about the page before this post.
    var heard: [String]?

    public static let summaryLimit = 280

    public static func group(
        name: String, template: GroupTemplate, showStatus: Bool,
        adminTags: Bool? = nil, docDefault: GroupDocAccess? = nil,
        isPublic: Bool? = nil, summary: String? = nil
    ) -> GroupPost {
        GroupPost(kind: .group, name: name, template: template, showStatus: showStatus,
                  adminTags: adminTags, docDefault: docDefault, isPublic: isPublic, summary: summary)
    }

    public static func channel(_ room: String, name: String, order: Int, channelKind: ChannelKind = .text) -> GroupPost {
        GroupPost(kind: .channel, name: name, room: room, order: order, channelKind: channelKind)
    }

    static func linksRoom(_ room: String) -> GroupPost { GroupPost(kind: .linksRoom, room: room) }

    public static func docPool(_ room: String, order: Int) -> GroupPost {
        GroupPost(kind: .doc, room: room, order: order, restricted: false, pool: true)
    }

    public static func doc(
        _ room: String, docKind: GroupDocKind, restricted: Bool, order: Int, docID: UUID? = nil
    ) -> GroupPost {
        GroupPost(kind: .doc, room: room, order: order, docKind: docKind, restricted: restricted, pool: false, docID: docID)
    }

    public static func channelRemoved(_ room: String) -> GroupPost {
        GroupPost(kind: .channelRemoved, room: room)
    }

    public static func snapshot(of group: Group) -> GroupPost {
        let entries = group.channels.map { Entry(room: $0.room, name: $0.name, order: $0.order, retired: false, channelKind: $0.kind) }
            + group.retired.map { Entry(room: $0.room, name: $0.name, order: $0.order, retired: true, channelKind: $0.kind) }
        let docs = (group.docs + group.docPool).map {
            DocEntry(room: $0.room, docKind: $0.docKind, restricted: $0.restricted, pool: $0.pool, order: $0.order, retired: false, docID: $0.docID)
        } + group.retiredDocs.map {
            DocEntry(room: $0.room, docKind: $0.docKind, restricted: $0.restricted, pool: $0.pool, order: $0.order, retired: true, docID: $0.docID)
        }
        return GroupPost(
            kind: .snapshot, name: group.name, template: group.template, showStatus: group.showStatus,
            entries: entries, adminTags: group.adminTags, docDefault: group.docDefault,
            docs: docs.isEmpty ? nil : docs,
            isPublic: group.isPublic ? true : nil,
            summary: group.summary.isEmpty ? nil : group.summary,
            // Left out when this phone doesn't have all of it, so nobody takes a part for the whole, and in a
            // group where nobody has opened the roles page.
            roles: group.roles.isIncomplete || !(group.roles.everExisted || group.roles.ask != nil) ? nil : group.roles.forSnapshot(),
            rolesUnknown: group.roles.isIncomplete ? true : nil,
            articles: group.articles
        )
    }

    /// `version` is the role's own count of changes this one was made from. A new role's is 0.
    static func role(_ role: GroupCustomRole, version: Int = 0) -> GroupPost { GroupPost(kind: .role, role: role, version: version) }
    static func roleException(_ id: UUID, room: String, access: RoleChannelAccess) -> GroupPost {
        GroupPost(kind: .roleException, room: room, roleID: id, channelAccess: access)
    }
    static func roleRemoved(_ id: UUID) -> GroupPost { GroupPost(kind: .roleRemoved, roleID: id) }
    static func roleAssigned(_ id: UUID?, to username: String) -> GroupPost {
        GroupPost(kind: .roleAssigned, roleID: id, username: username.lowercased())
    }
    static func memberLowered(_ username: String) -> GroupPost { GroupPost(kind: .memberLowered, username: username.lowercased()) }
    static func rolesAsked(_ id: UUID) -> GroupPost { GroupPost(kind: .rolesAsked, requestID: id) }
    static func supports(_ features: [String]) -> GroupPost { GroupPost(kind: .supports, features: features) }
    static func rolesSettled(_ rooms: [String], revision: Int) -> GroupPost {
        GroupPost(kind: .rolesSettled, revision: revision, settled: rooms)
    }
    static func channelRequest(_ id: UUID, name: String, access: [String: RoleChannelAccess]) -> GroupPost {
        GroupPost(kind: .channelRequest, name: name, requestID: id, roleAccess: access.isEmpty ? nil : access)
    }
    static func channelRequestDone(_ id: UUID) -> GroupPost { GroupPost(kind: .channelRequestDone, requestID: id) }
    static func memberInvited(_ username: String) -> GroupPost { GroupPost(kind: .memberInvited, username: username.lowercased()) }
    static func memberRemoved(_ username: String) -> GroupPost { GroupPost(kind: .memberRemoved, username: username.lowercased()) }
    static func memberAdded(_ username: String, joinAs: RoleJoin, before: String?) -> GroupPost {
        GroupPost(kind: .memberAdded, username: username.lowercased(), joinAs: joinAs, before: before)
    }

    /// `heard` is who this tells for the first time, so the owner's phone knows whom it still has to tell.
    static func articles(_ ref: GroupPageRef?, heard: [String] = []) -> GroupPost {
        GroupPost(kind: .articles, articles: ref, heard: heard.isEmpty ? nil : heard)
    }

    public static func binding(to group: String, kind: ChannelKind = .text) -> GroupPost {
        GroupPost(kind: .binding, room: group, channelKind: kind)
    }

    public static func docBinding(to group: String) -> GroupPost {
        GroupPost(kind: .binding, room: group, channelKind: .doc)
    }

    public func encoded() throws -> String {
        String(decoding: try JSONEncoder().encode(self), as: UTF8.self)
    }

    /// A post as read from a room, or nil if it isn't one this version understands.
    public static func decode(_ body: String) -> GroupPost? {
        guard body.utf8.count <= 65_536, let post = try? JSONDecoder().decode(GroupPost.self, from: Data(body.utf8)),
              post.v == 1 else { return nil }
        switch post.kind {
        case .group:
            guard let name = post.name, GroupNames.group(name) == name, post.template != nil,
                  (post.summary?.count ?? 0) <= summaryLimit else { return nil }
        case .channel:
            guard post.channelKind != .doc,
                  let room = post.room, GroupNames.isRoomID(room), let name = post.name,
                  GroupNames.channel(name) == name, let order = post.order, (0...10_000).contains(order) else { return nil }
        case .doc:
            // Titles and names never enter group-room doc listings.
            guard post.name == nil,
                  let room = post.room, GroupNames.isRoomID(room),
                  let order = post.order, (0...10_000).contains(order) else { return nil }
            if post.pool == true {
                guard post.docKind == nil, post.restricted != true else { return nil }
            } else {
                guard post.docKind != nil, post.restricted != nil else { return nil }
            }
        case .channelRemoved, .channelEmptied, .binding, .linksRoom:
            guard let room = post.room, GroupNames.isRoomID(room) else { return nil }
        case .snapshot:
            guard let name = post.name, GroupNames.group(name) == name, post.template != nil,
                  (post.summary?.count ?? 0) <= summaryLimit,
                  let entries = post.entries, entries.count <= 500,
                  entries.allSatisfy({
                      $0.channelKind != .doc && GroupNames.isRoomID($0.room)
                          && GroupNames.channel($0.name) == $0.name && (0...10_000).contains($0.order)
                  })
            else { return nil }
            if let docs = post.docs {
                guard docs.count <= 500,
                      docs.allSatisfy({
                          GroupNames.isRoomID($0.room) && (0...10_000).contains($0.order)
                              && ($0.pool ? ($0.docKind == nil && !$0.restricted) : $0.docKind != nil)
                      })
                else { return nil }
            }
            if let roles = post.roles, !roles.isValid { return nil }
        case .role:
            guard post.role?.isValid == true else { return nil }
        case .roleRemoved:
            guard post.roleID != nil else { return nil }
        case .roleException:
            guard post.roleID != nil, post.channelAccess != nil, let room = post.room, GroupNames.isRoomID(room) else { return nil }
        case .rolesAsked:
            guard post.requestID != nil else { return nil }
        case .rolesSettled:
            guard (post.revision ?? -1) >= 0, let rooms = post.settled, rooms.count <= 1_000, rooms.allSatisfy(GroupNames.isRoomID) else { return nil }
        case .roleAssigned, .memberInvited, .memberRemoved, .memberLowered, .memberAdded:
            guard let username = post.username, !GroupsModel.handle(username).isEmpty, username.count <= 64,
                  post.kind != .memberAdded || post.joinAs != nil else { return nil }
        case .supports:
            guard (post.features?.count ?? 0) <= 20 else { return nil }
        case .channelRequest:
            guard post.requestID != nil, let name = post.name, GroupNames.channel(name) == name else { return nil }
        case .channelRequestDone:
            guard post.requestID != nil else { return nil }
        case .articles:
            guard post.articles?.isValid != false else { return nil }
        }
        return post
    }
}

/// What a new group starts with, so it isn't empty.
public enum GroupTemplate: String, Codable, Sendable, CaseIterable, Identifiable {
    case workplace, family, club, empty

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .workplace: "Workplace"
        case .family: "Family"
        case .club: "Club"
        case .empty: "Empty"
        }
    }

    /// The channels it starts with, in order.
    public var channels: [String] {
        switch self {
        case .workplace: ["general", "random"]
        case .family: ["chat"]
        case .club: ["chat", "events"]
        case .empty: ["general"]
        }
    }

    public var summary: String { channels.map { "#\($0)" }.joined(separator: ", ") }
}

/// The rules for names, checked when typed and again when read from a room.
public enum GroupNames {
    public static let groupLimit = 60
    public static let channelLimit = 30

    /// A group's name trimmed, or nil if it's empty or too long.
    public static func group(_ typed: String) -> String? {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= groupLimit, !name.contains(where: \.isNewline) else { return nil }
        return name
    }

    /// A channel's name as Totality writes it: lowercase letters, digits and dashes, with spaces as dashes
    /// and any leading # dropped. Nil if nothing is left or it's too long.
    public static func channel(_ typed: String) -> String? {
        var name = typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while name.hasPrefix("#") { name.removeFirst() }
        name = name.replacingOccurrences(of: " ", with: "-")
        guard !name.isEmpty, name.count <= channelLimit,
              name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }),
              name.first != "-", name.last != "-" else { return nil }
        return name
    }

    public static func isRoomID(_ room: String) -> Bool {
        room.hasPrefix("!") && (2...255).contains(room.utf8.count) && !room.contains(where: { $0.isWhitespace })
    }
}
