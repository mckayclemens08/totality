import Foundation
import TotalityCore

/// Someone in a group, with their role.
public struct GroupMember: Hashable, Sendable, Identifiable {
    public let username: String
    public let role: GroupRole
    public let isInvited: Bool
    /// The custom role they have, on top of `role`, which is then Member.
    public var customRole: GroupCustomRole?

    public var id: String { username }
    public var roleName: String { customRole?.name ?? role.name }

    public init(username: String, role: GroupRole, isInvited: Bool = false, customRole: GroupCustomRole? = nil) {
        self.username = username
        self.role = role
        self.isInvited = isInvited
        self.customRole = customRole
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

/// One of a group's docs, or an unclaimed doc pool room. Never carries a title or name.
public struct GroupDoc: Hashable, Sendable, Identifiable {
    public let room: String
    public var docKind: GroupDocKind?
    public var restricted: Bool
    public var pool: Bool
    public var order: Int
    public var docID: UUID?

    public var id: String { room }

    public init(
        room: String,
        docKind: GroupDocKind? = nil,
        restricted: Bool = false,
        pool: Bool = false,
        order: Int,
        docID: UUID? = nil
    ) {
        self.room = room
        self.docKind = docKind
        self.restricted = restricted
        self.pool = pool
        self.order = order
        self.docID = docID
    }
}

/// A group as this device reads it from its room's history.
public struct Group: Hashable, Sendable, Identifiable {
    public let room: String
    public let name: String
    public let template: GroupTemplate
    public let showStatus: Bool
    /// Every channel the group lists, in order. Whether you're in each is separate.
    public let channels: [GroupChannel]
    public internal(set) var members: [GroupMember]
    /// Channels the group took away. Their rooms still exist, so removing someone still cleans them up.
    public var retired: [GroupChannel] = []
    /// Default access for Members on inherited docs.
    public var docDefault: GroupDocAccess = .edit
    /// Claimed doc rooms listed by the group, in order.
    public var docs: [GroupDoc] = []
    /// Unclaimed owner-allocated pool rooms holding only the owner and admins.
    public var docPool: [GroupDoc] = []
    /// Retired doc and pool rooms, kept for removal/leave cleanup.
    public var retiredDocs: [GroupDoc] = []
    /// Some of the group room's posts couldn't be opened on this device, so its channel list may be short.
    public var hasUnreadable = false
    /// The channel list itself may be missing something: a gap no later snapshot covered.
    public var listingIncomplete = false
    public var adminTags = false
    /// Decision A2 (X11): Public exposes only name, picture, description and member count.
    public var isPublic = false
    public var summary = ""
    /// Custom roles, who has them, and what's waiting because of them.
    public var roles = GroupRoles()
    /// Where handing the group to a new owner stands. Nil when nobody has offered it.
    public var handover: GroupHandover?
    /// People whose app said it understands handovers.
    var knowsHandover: Set<String> = []
    /// The page the group's articles go out under, as its owner last said, never an admin. Nothing is done with it until
    /// the server's binding shows it was made for this group (`GroupsModel.place`).
    public var articles: GroupPageRef?
    public var articlesPage: UUID? { articles?.page }
    /// Where invite links' secrets reach the admins. Never listed as a channel or a doc.
    public var linksRoom: String?
    /// Everyone who was in the group when the owner said so.
    var articlesHeard: Set<String> = []

    public struct PublicSummary: Equatable, Sendable {
        public let name: String
        public let description: String
        public let memberCount: Int
        public let hasPicture: Bool
    }

    /// What becomes public when a group goes Public. Channels, docs, and members are never included.
    public var publicSummary: PublicSummary? {
        guard isPublic else { return nil }
        return PublicSummary(
            name: name,
            description: summary,
            memberCount: members.filter { !$0.isInvited }.count,
            hasPicture: false
        )
    }

    public var id: String { room }

    public enum Binding: Equatable, Sendable { case bound, notBound, unknown }
    public enum BindingTarget: Equatable, Sendable {
        case channel(adminsOnly: Bool)
        case doc
    }

    /// Whether a channel room's history binds it to `group`. The channel must have been made by the group's
    /// owner (only the owner makes rooms, and nobody else is ever given the creator's level), and its first
    /// binding post from an admin or the owner must name this group: a channel belongs to one group for good.
    /// Unknown when posts before the first readable binding couldn't be opened.
    public static func binding(_ channel: SharedRoomHistory, to group: String, owner: String?, adminsOnly: Bool = false) -> Binding {
        binding(channel, to: group, owner: owner, target: .channel(adminsOnly: adminsOnly))
    }

    /// Explicit binding check for channel rooms (normal or admin-only) and group doc rooms.
    public static func binding(_ room: SharedRoomHistory, to group: String, owner: String?, target: BindingTarget) -> Binding {
        guard room.isEncrypted, let owner else { return .notBound }
        guard case .roles(let opening)? = room.events.first else { return .notBound }
        let creators = Set(room.groupOpening(opening).filter { $0.value >= GroupRole.owner.rawValue }.map { $0.key.lowercased() })
        guard creators == [owner.lowercased()] else { return .notBound }
        var levels: [String: Int] = [:]
        var unreadable = false
        for (index, event) in room.events.enumerated() {
            switch event {
            case .roles(let now):
                levels = index == 0 ? room.groupOpening(now) : now
            case .post(_, let sender, _, let body):
                guard (levels[sender] ?? 0) >= GroupRole.manageLevel, let post = GroupPost.decode(body), post.kind == .binding else { continue }
                let kindMatches: Bool = switch target {
                case .channel(let adminsOnly):
                    post.channelKind != .doc && (post.channelKind == .adminWiki) == adminsOnly
                case .doc:
                    post.channelKind == .doc
                }
                if post.room == group && kindMatches { return .bound }
                // A first binding naming some other group settles it, unless an earlier one couldn't be read.
                return unreadable ? .unknown : .notBound
            case .unreadable:
                unreadable = true
            }
        }
        // A binding older than what loaded can't be ruled out.
        return unreadable || !room.reachedStart ? .unknown : .notBound
    }

    /// The group's owner: the one member at the creator's level.
    public var owner: String? { members.first { $0.role == .owner && !$0.isInvited }?.username }

    public func role(of username: String?) -> GroupRole? {
        guard let username else { return nil }
        return members.first { $0.username.lowercased() == username.lowercased() && !$0.isInvited }?.role
    }

    /// Someone in the group's room, as this group's roles have them.
    func member(_ person: SharedRoomMember) -> GroupMember {
        GroupMember(username: person.username, role: GroupRole(level: person.level) ?? .guest, isInvited: person.isInvited,
                    customRole: roles.role(of: person.username, level: person.level))
    }

    // Identify the accepted edit even when two editors sent identical names.
    var removedRooms: Set<String> = []
    var emptiedRooms: Set<String> = []
    var renameIDs: [String: UUID] = [:]
    var maxHistoricalLevels: [String: Int] = [:]
    /// The default access the owner set last. An admin's post repeats it but can't change what the owner's phone hands out.
    var ownerDocDefault: GroupDocAccess?
    /// Docs whose access an admin's post changed after they were listed, or that only an admin's listing says are open.
    /// The owner's phone raises nobody in these, and nobody new is let into an open one.
    var docsChangedByAdmin: Set<String> = []

    /// Replays a group room's history. Posts count only from someone who was an admin or the owner when they
    /// sent them; anything else is ignored. Nil until a group post has come from one.
    public static func reading(_ history: SharedRoomHistory, room: String, knownRemoved: Set<String> = []) -> Group? {
        replay(history, room: room, knownRemoved: knownRemoved, joining: nil)
    }

    static func replay(_ history: SharedRoomHistory, room: String, knownRemoved: Set<String>,
                       joining: ((JoinActivity) -> Void)?) -> Group? {
        guard history.isEncrypted else { return nil }
        var levels: [String: Int] = [:]
        var maxHistorical: [String: Int] = [:]
        var header: GroupPost?
        var ownerDocDefault: GroupDocAccess?
        var changedByAdmin = Set<String>()
        var channels: [String: GroupChannel] = [:]
        var retired: [String: GroupChannel] = [:]
        var docsByRoom: [String: GroupDoc] = [:]
        var retiredDocs: [String: GroupDoc] = [:]
        var renameIDs: [String: UUID] = [:]
        var removed = Set<String>()
        var emptied = Set<String>()
        var unreadable = false
        // Sticky: a group with any gap is never trusted for deleting or removing.
        var sawGap = false
        var roles = GroupRoles()
        // A long history is cut off at the start. What was there may be about roles, so nothing is assumed.
        if !history.reachedStart { roles.sawGap() }
        var handover: GroupHandover?
        var knowsHandover = Set<String>()
        var articles: GroupPageRef?
        var linksRoom: String?
        var ownerSaidPage = false
        var articlesHeard: Set<String> = []
        // Deleted posts, put back in their place by date.
        var removals = history.removals[...]
        func missed(until date: Date) {
            while let next = removals.first, next.date <= date {
                handover?.missed(from: next.sender, at: next.date)
                removals.removeFirst()
            }
        }
        let here = Set(history.members.map { $0.username.lowercased() })
        var lastDate = Date.distantPast
        // A database has one room for its editors' views: the first one listed. A second phone's claim is ignored, so
        // its room stays in the pool. One listed as open to the group is never right.
        func isExtra(_ kind: GroupDocKind?, _ docID: UUID?, restricted: Bool, room: String) -> Bool {
            guard kind?.isCompanion == true else { return false }
            return !restricted || docID == nil
                || docsByRoom.values.contains { $0.room != room && $0.docKind == kind && $0.docID == docID }
        }
        // Docs last known to be restricted. Kept when a gap clears the listing, so nothing an admin posts after one can
        // open a doc the owner restricted. Only the owner can.
        var lastRestricted = Set<String>()
        func isRestricted(_ room: String, listed: Bool, byOwner: Bool) -> Bool {
            if listed { lastRestricted.insert(room) } else if byOwner { lastRestricted.remove(room) }
            return lastRestricted.contains(room)
        }
        for (index, event) in history.events.enumerated() {
            switch event {
            case .roles(let now):
                let before = levels
                levels = index == 0 ? history.groupOpening(now) : now
                if index > 0 { roles.levelsChanged(from: before, to: levels, docDefault: header?.docDefault ?? .edit, at: lastDate) }
                for (user, level) in levels {
                    let key = user.lowercased()
                    maxHistorical[key] = max(maxHistorical[key] ?? 0, level)
                }
            case .post(let eventID, let sender, let date, let body):
                lastDate = max(lastDate, date)
                missed(until: date)
                if let step = HandoverStep.decode(body) {
                    guard let owner = levels.first(where: { $0.value >= GroupRole.owner.rawValue })?.key else { continue }
                    var next = handover ?? GroupHandover(owner: owner, room: room)
                    // Who was in the room then isn't kept, only who had a level and who is here now.
                    if next.take(step, from: sender, at: date, people: here.union(levels.keys.map { $0.lowercased() }),
                                 rooms: Set([room] + channels.keys + docsByRoom.filter { !$0.value.pool }.keys)) { handover = next }
                    continue
                }
                let decoded = GroupPost.decode(body)
                if decoded?.kind == .supports, decoded?.features?.contains(GroupHandover.feature) == true { knowsHandover.insert(sender.lowercased()) }
                guard let post = decoded else { continue }
                if let joining, post.kind == .memberInvited, let username = post.username {
                    let handle = GroupsModel.handle(username)
                    let pending = roles.invited.contains { $0.username == handle }
                    let started = roles.adding[handle]?.isInvitation == true
                    _ = roles.take(post, from: sender, levels: levels, docDefault: header?.docDefault ?? .edit, at: date)
                    let waiting = roles.invited.contains { $0.username == handle }
                    if !pending && waiting {
                        joining(JoinActivity(id: eventID, date: date, username: handle, decision: .asked(by: sender)))
                    } else if pending && !waiting {
                        // A finish post alone can also mean cleanup. Never infer rejection from a departure.
                        if history.members.contains(where: { $0.username.lowercased() == handle && !$0.isInvited }) {
                            joining(JoinActivity(id: eventID, date: date, username: handle, decision: .admitted))
                        } else if !started && !history.members.contains(where: { $0.username.lowercased() == handle }) {
                            joining(JoinActivity(id: eventID, date: date, username: handle, decision: .declined))
                        }
                    }
                    continue
                }
                guard !roles.take(post, from: sender, levels: levels, docDefault: header?.docDefault ?? .edit, at: date) else { continue }
                // Someone whose custom role lets them may rename a channel the group already lists, and no more.
                let renames = post.kind == .channel && post.channelKind == .text && roles.renames(sender, levels: levels)
                    && post.room.flatMap { channels[$0] }.map { $0.kind == .text && $0.order == post.order } == true
                guard (levels[sender] ?? 0) >= GroupRole.manageLevel || renames else { continue }
                switch post.kind {
                case .linksRoom:
                    if (levels[sender] ?? 0) >= GroupRole.owner.rawValue { linksRoom = post.room }
                case .group:
                    roles.docDefaultChanged(from: header?.docDefault ?? .edit, to: post.docDefault ?? .edit, levels: levels, at: date)
                    header = post
                    if (levels[sender] ?? 0) >= GroupRole.owner.rawValue { ownerDocDefault = post.docDefault ?? .edit }
                case .channel:
                    if let channelRoom = post.room, !removed.contains(channelRoom), let name = post.name, let order = post.order {
                        // Decoding requires canonical names. Resolve collisions in timeline order.
                        guard !channels.values.contains(where: {
                            $0.room != channelRoom && $0.kind == post.channelKind && $0.name == name
                        }) else { continue }
                        renameIDs[channelRoom] = post.renameID
                        roles.finished(request: post.requestID)
                        channels[channelRoom] = GroupChannel(room: channelRoom, name: name, order: order, kind: post.channelKind)
                    }
                case .doc:
                    guard let docRoom = post.room, !removed.contains(docRoom), let order = post.order else { continue }
                    if post.pool == true {
                        guard (levels[sender] ?? 0) >= GroupRole.owner.rawValue, docsByRoom[docRoom] == nil else { continue }
                        docsByRoom[docRoom] = GroupDoc(room: docRoom, docKind: nil, restricted: false, pool: true, order: order)
                    } else if let docKind = post.docKind, let restricted = post.restricted {
                        guard !isExtra(docKind, post.docID, restricted: restricted, room: docRoom) else { continue }
                        let byOwner = (levels[sender] ?? 0) >= GroupRole.owner.rawValue
                        if let existing = docsByRoom[docRoom], !existing.pool {
                            // First claim in timeline order wins; only restricted toggles with matching identity count.
                            guard existing.docKind == docKind,
                                  (existing.docID == nil && post.docID == nil) || existing.docID == post.docID else { continue }
                            if byOwner {
                                changedByAdmin.remove(docRoom)
                            } else if existing.restricted, !restricted {
                                // Only the owner opens a restricted doc to the group. The app offers it to nobody else.
                                continue
                            } else if existing.restricted != restricted {
                                changedByAdmin.insert(docRoom)
                            }
                            docsByRoom[docRoom] = GroupDoc(
                                room: docRoom, docKind: docKind,
                                restricted: isRestricted(docRoom, listed: restricted, byOwner: byOwner), pool: false,
                                order: order, docID: existing.docID ?? post.docID
                            )
                        } else {
                            docsByRoom[docRoom] = GroupDoc(
                                room: docRoom, docKind: docKind,
                                restricted: isRestricted(docRoom, listed: restricted, byOwner: byOwner), pool: false,
                                order: order, docID: post.docID
                            )
                        }
                    }
                case .channelRemoved:
                    // Deleting a channel or doc is the owner's alone; an admin's removal post is ignored.
                    guard let id = post.room, (levels[sender] ?? 0) >= GroupRole.owner.rawValue else { continue }
                    removed.insert(id)
                    renameIDs[id] = nil
                    if let gone = channels.removeValue(forKey: id) { retired[id] = gone }
                    if let goneDoc = docsByRoom.removeValue(forKey: id) { retiredDocs[id] = goneDoc }
                case .channelEmptied:
                    if let id = post.room, removed.contains(id), (levels[sender] ?? 0) >= GroupRole.owner.rawValue {
                        emptied.insert(id)
                    }
                case .articles:
                    guard (levels[sender] ?? 0) >= GroupRole.owner.rawValue else { continue }
                    if articles != post.articles { articlesHeard = [] }
                    articles = post.articles
                    articlesHeard.formUnion((post.heard ?? []).map { $0.lowercased() })
                    ownerSaidPage = true
                case .binding, .role, .roleRemoved, .roleException, .roleAssigned, .memberLowered, .rolesAsked, .supports, .rolesSettled,
                     .channelRequest, .channelRequestDone, .memberInvited, .memberRemoved, .memberAdded:
                    continue
                case .snapshot:
                    if header == nil { header = post }
                    roles.take(snapshot: post.roles, isUnknown: post.rolesUnknown == true)
                    // Snapshots come from an admin who could read the whole history, so after a gap
                    // this device couldn't read, the latest one stands in for everything before it.
                    let fromOwner = (levels[sender] ?? 0) >= GroupRole.owner.rawValue
                    // An admin's snapshot says nothing about the page: only the owner can. One without it, such as an
                    // older app's, doesn't mean there is none.
                    if fromOwner, !ownerSaidPage || unreadable, let ref = post.articles, ref.isValid {
                        if articles != ref { articlesHeard = [] }
                        articles = ref
                        ownerSaidPage = true
                    }
                    if unreadable {
                        channels.removeAll()
                        docsByRoom.removeAll()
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
                    for entry in post.docs ?? [] {
                        let id = entry.room
                        var doc = GroupDoc(
                            room: id, docKind: entry.docKind, restricted: entry.restricted,
                            pool: entry.pool, order: entry.order, docID: entry.docID
                        )
                        if removed.contains(id) || (entry.retired && fromOwner) {
                            removed.insert(id)
                            retiredDocs[id] = retiredDocs[id] ?? docsByRoom.removeValue(forKey: id) ?? doc
                        } else if entry.retired || isExtra(entry.docKind, entry.docID, restricted: entry.restricted, room: id) {
                            continue
                        } else if docsByRoom[id] == nil {
                            // Everyone made an admin is let into spare rooms, so one can't be a doc the owner restricted.
                            if doc.pool, !fromOwner, lastRestricted.contains(id) { continue }
                            if !doc.pool { doc.restricted = isRestricted(id, listed: entry.restricted, byOwner: fromOwner) }
                            docsByRoom[id] = doc
                            if fromOwner { changedByAdmin.remove(id) } else if !doc.restricted { changedByAdmin.insert(id) }
                        }
                    }
                }
            case .unreadable(_, let sender, let date):
                missed(until: date)
                handover?.missed(from: sender, at: date)
                // A missing management post could have removed any listed room.
                // A snapshot carries no proof that it includes that change.
                if levels[sender] == nil || (levels[sender] ?? 0) >= GroupRole.manageLevel {
                    unreadable = true
                    sawGap = true
                    roles.sawGap()
                    channels.removeAll()
                    docsByRoom.removeAll()
                    renameIDs.removeAll()
                }
            }
        }
        missed(until: .distantFuture)
        removed.formUnion(knownRemoved)
        for id in knownRemoved {
            if let old = channels.removeValue(forKey: id) { retired[id] = old }
            if let oldDoc = docsByRoom.removeValue(forKey: id) { retiredDocs[id] = oldDoc }
            renameIDs[id] = nil
        }
        guard let header, let name = header.name, let template = header.template else { return nil }
        let members = history.members.compactMap { member -> GroupMember? in
            let level = levels[member.username] ?? member.level
            maxHistorical[member.username.lowercased()] = max(maxHistorical[member.username.lowercased()] ?? 0, level)
            return GroupMember(username: member.username, role: GroupRole(level: level) ?? .guest, isInvited: member.isInvited,
                               customRole: roles.role(of: member.username, level: level))
        }
        .sorted { ($0.role, $1.username) > ($1.role, $0.username) }
        var group = Group(
            room: room, name: name, template: template, showStatus: header.showStatus ?? false,
            channels: channels.values.sorted { ($0.order, $0.name) < ($1.order, $1.name) }, members: members
        )
        group.docDefault = header.docDefault ?? .edit
        group.roles = roles
        group.handover = handover
        group.knowsHandover = knowsHandover
        group.articles = articles
        group.linksRoom = linksRoom
        group.articlesHeard = articlesHeard
        group.docs = docsByRoom.values.filter { !$0.pool }.sorted { ($0.order, $0.room) < ($1.order, $1.room) }
        group.docPool = docsByRoom.values.filter(\.pool).sorted { ($0.order, $0.room) < ($1.order, $1.room) }
        group.retiredDocs = retiredDocs.values.sorted { ($0.order, $0.room) < ($1.order, $1.room) }
        group.removedRooms = removed
        group.emptiedRooms = emptied
        group.renameIDs = renameIDs
        group.maxHistoricalLevels = maxHistorical
        group.ownerDocDefault = ownerDocDefault
        group.docsChangedByAdmin = changedByAdmin
        group.adminTags = header.adminTags ?? false
        group.isPublic = header.isPublic ?? false
        group.summary = String((header.summary ?? "").prefix(GroupPost.summaryLimit))
        group.hasUnreadable = sawGap
        group.listingIncomplete = unreadable
        group.retired = retired.values.sorted { $0.name < $1.name }
        return group
    }
}

extension SharedRoomHistory {
    func groupOpening(_ levels: [String: Int]) -> [String: Int] {
        if let openingCreators { return openingCreators }
        return reachedStart ? levels : levels.filter { $0.value >= GroupRole.owner.rawValue }
    }
}
