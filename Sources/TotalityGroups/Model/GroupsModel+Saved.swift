import Foundation
import TotalityCore

/// What Groups last showed, sealed with the account's own keys so it opens at once and offline (GAP-69).
/// It's only ever something to look at. Rights come from the rooms, so nothing here lets anyone do anything.
public struct GroupsSnapshot: Codable, Equatable, Sendable {
    public static let key = "live.groups"
    var account: String?
    var groups: [SavedGroup] = []
    /// Names of the groups you're in, so a group you're taken out of can be named once.
    var names: [String: String] = [:]
}

struct SavedGroup: Codable, Equatable, Sendable {
    struct Channel: Codable, Equatable, Sendable {
        var room: String
        var name: String
        var order: Int
        var kind: ChannelKind

        init(_ channel: GroupChannel) {
            (room, name, order, kind) = (channel.room, channel.name, channel.order, channel.kind)
        }

        var channel: GroupChannel { GroupChannel(room: room, name: name, order: order, kind: kind) }
    }

    struct Member: Codable, Equatable, Sendable {
        var username: String
        var role: GroupRole
        var isInvited: Bool
        var customRole: GroupCustomRole?
    }

    var room: String
    var name: String
    var template: GroupTemplate
    var showStatus: Bool
    var isPublic: Bool
    var summary: String
    var ownRole: GroupRole
    var ownRoleName: String
    /// Only channels this person could open.
    var channels: [Channel]
    var members: [Member]
    var unread: [String: Int]
    /// The last page of each forum and wiki, by room.
    var forums: [String: [Forum.Item]] = [:]
    var wikis: [String: [Wiki.Page]] = [:]
    var calendar: [GroupCalendar.Item]?
    /// Calendar answers an admin's catch-up copy carried. They aren't part of the item's own coding.
    var reported: [UUID: [String: RSVP]] = [:]

    var group: Group {
        var group = Group(room: room, name: name, template: template, showStatus: showStatus,
                          channels: channels.map(\.channel),
                          members: members.map { GroupMember(username: $0.username, role: $0.role, isInvited: $0.isInvited, customRole: $0.customRole) })
        group.isPublic = isPublic
        group.summary = summary
        return group
    }

    /// Whether a role may read a channel at all, whatever a custom role takes away.
    static func reads(_ kind: ChannelKind, as role: GroupRole) -> Bool {
        switch kind {
        case .text, .voice: true
        case .forum, .calendar, .wiki: role >= .member
        case .adminWiki: role.manages
        case .doc: false
        }
    }

    /// Without the channels that `keep` refuses, and what was in them.
    func keeping(_ keep: (Channel) -> Bool) -> SavedGroup {
        var copy = self
        copy.channels = channels.filter(keep)
        let rooms = Set(copy.channels.map(\.room))
        copy.unread = unread.filter { rooms.contains($0.key) }
        copy.forums = forums.filter { rooms.contains($0.key) }
        copy.wikis = wikis.filter { rooms.contains($0.key) }
        if !copy.channels.contains(where: { $0.kind == .calendar }) { (copy.calendar, copy.reported) = (nil, [:]) }
        return copy
    }
}

extension GroupsModel {
    // MARK: Showing

    /// A group as it was last shown, until its room is read again. For showing only.
    public func savedGroup(_ room: String) -> Group? {
        let current = latestRoom(room)
        guard !closed, group(current) == nil else { return nil }
        return savedGroups[current]?.group
    }

    /// Whether this group is only what was saved. Nothing can be changed or sent in it.
    public func isSaved(_ group: Group) -> Bool {
        savedGroups[group.room] != nil && !groups.contains { $0.room == group.room }
    }

    /// The channels to list: checked ones, or the saved ones while the group is only a saved copy.
    func shownChannels(of group: Group) -> [GroupChannel] {
        isSaved(group) ? savedGroups[group.room]?.channels.map(\.channel) ?? [] : channels(of: group)
    }

    func shownUnread(_ channel: GroupChannel, in group: Group) -> Int {
        (isSaved(group) ? savedGroups[group.room]?.unread[channel.room] : unread[channel.room]) ?? 0
    }

    func shownRoleName(in group: Group) -> String? {
        isSaved(group) ? savedGroups[group.room]?.ownRoleName : customRole(in: group)?.name ?? ownRole(in: group)?.name
    }

    func shownWiki(_ channel: GroupChannel, in group: Group) -> Wiki? {
        isSaved(group) ? savedGroups[group.room]?.wikis[channel.room].map(Wiki.init(saved:)) : wikis[channel.room]
    }

    func shownCalendar(of group: Group) -> GroupCalendar? {
        guard isSaved(group) else { return applyWaiting(to: calendars[group.room], of: group) }
        guard let saved = savedGroups[group.room] else { return nil }
        return applyWaiting(to: saved.calendar.map { GroupCalendar(saved: $0, reported: saved.reported) }, of: group)
    }

    func savedForum(of group: Group) -> Forum? {
        guard isSaved(group), let saved = savedGroups[group.room] else { return nil }
        return saved.forums.values.first.map(Forum.init(saved:))
    }

    /// Why a group that's only a saved copy hasn't been read, or nil while it still may be.
    var savedProblem: String? {
        switch phase {
        case .loading: nil
        case .unavailable(let reason): reason
        case .ready: "Some groups or channels didn’t load."
        }
    }

    /// Pills for groups that haven't been read yet, which stay beside the ones that have.
    public func keptPills(saved pills: [GroupPillCopy]) -> [GroupPillCopy] {
        guard !closed else { return [] }
        let known = Set(pills.map(\.room))
        let mine = savedGroups.values.filter { !known.contains($0.room) }.sorted { $0.name < $1.name }.map { saved in
            GroupPillCopy(room: saved.room, name: saved.name,
                          unread: saved.channels.filter { $0.kind == .text }.reduce(0) { $0 + (saved.unread[$1.room] ?? 0) })
        }
        guard phase == .ready else {
            let live = Set(groups.map(\.room))
            return (pills + mine).filter { !live.contains($0.room) && !hiddenRooms.contains($0.room) }
        }
        return Self.mergedHomePills(live: [], saved: pills + mine, unresolvedRooms: unresolvedRooms.subtracting(groups.map(\.room)),
                                    hiddenRooms: hiddenRooms)
    }

    // MARK: Opening

    /// Opens the saved copy. Every refresh waits for it, so an older copy never lands on top of a newer read.
    public func restoreSaved() async {
        guard !closed, let store = snapshotStore else { return }
        if let restoringSaved { return await restoringSaved.value }
        let task = Task { [weak self] in
            let loaded = await store.load(GroupsSnapshot.self, key: GroupsSnapshot.key)
            let waiting = await store.load(GroupsOutboxFile.self, key: GroupsOutboxFile.key)
            self?.adopt(loaded, from: store)
            if self?.snapshotStore === store { self?.adopt(waiting) }
        }
        restoringSaved = task
        await task.value
    }

    func adopt(_ loaded: GroupsSnapshot?, from store: SavedSnapshotStore) {
        guard !closed, snapshotStore === store else { return }
        savedIsRead = true
        let mine = loaded.flatMap { $0.account == inviteAccountID?.uuidString ? $0 : nil }
        var found: [String: SavedGroup] = [:]
        for group in mine?.groups ?? [] where rooms.membership(in: group.room) != .left {
            found[group.room] = group.keeping {
                SavedGroup.reads($0.kind, as: group.ownRole) && rooms.membership(in: $0.room) != .left
            }
        }
        savedGroups = found
        adoptNames(mine?.names ?? [:])
        // What went while the app was closed goes from the file too, not only from here.
        if let mine, Set(found.values.map(\.room)) != Set(mine.groups.map(\.room))
            || mine.groups.contains(where: { $0.channels.count != found[$0.room]?.channels.count }) {
            savedLostAccess = true
            saveSaved()
        }
    }

    // MARK: Keeping

    /// Signing out takes the saved copy too, after any save already on its way.
    func eraseSaved() {
        guard let store = snapshotStore else { return }
        let saving = savingSaved
        snapshotStore = nil
        savedNeedsSaving = false
        savedIsRead = false
        savedGroups = [:]
        readForums = [:]
        eraseWaiting(from: store)
        Task {
            await saving?.value
            await store.remove(key: GroupsSnapshot.key)
        }
    }

    /// Brings the saved copy in line with what was just read. A group or channel that didn't load keeps what it had,
    /// and anything this person can't open any more goes, with what was in it.
    func updateSaved() {
        guard !closed, snapshotStore != nil, savedIsRead else { return }
        var next: [String: SavedGroup] = [:]
        for group in groups {
            let earlier = savedGroups[group.room]
            if stale.contains(group.room) {
                next[group.room] = earlier?.keeping { rooms.membership(in: $0.room) != .left }
            } else if let role = ownRole(in: group) {
                next[group.room] = copy(of: group, as: role, earlier: earlier)
            }
        }
        for room in unresolvedRooms where next[room] == nil && !groups.contains(where: { $0.room == room }) {
            next[room] = savedGroups[room]?.keeping { rooms.membership(in: $0.room) != .left }
        }
        guard next != savedGroups else { return }
        let had = Set(savedGroups.values.flatMap { [$0.room] + $0.channels.map(\.room) })
        if !had.isSubset(of: next.values.flatMap { [$0.room] + $0.channels.map(\.room) }) { savedLostAccess = true }
        savedGroups = next
        saveSaved()
    }

    private func copy(of group: Group, as role: GroupRole, earlier: SavedGroup?) -> SavedGroup {
        let had = Set(earlier?.channels.map(\.room) ?? [])
        // Listed and saved before, but this phone couldn't check it just now.
        let waiting = unchecked(in: group).filter { had.contains($0.room) && rooms.membership(in: $0.room) != .left }
        let open = (channels(of: group) + waiting)
            .filter { SavedGroup.reads($0.kind, as: role) && opens($0, in: group) }
            .sorted { $0.order < $1.order }
        var copy = SavedGroup(
            room: group.room, name: group.name, template: group.template, showStatus: group.showStatus,
            isPublic: group.isPublic, summary: group.summary, ownRole: role,
            ownRoleName: customRole(in: group)?.name ?? role.name, channels: open.map(SavedGroup.Channel.init),
            members: group.members.map { .init(username: $0.username, role: $0.role, isInvited: $0.isInvited, customRole: $0.customRole) },
            unread: [:]
        )
        for channel in open {
            copy.unread[channel.room] = unread[channel.room] ?? earlier?.unread[channel.room]
            switch channel.kind {
            case .forum:
                let read = readForums[channel.room].flatMap { $0.hasUnreadable ? nil : $0 }
                copy.forums[channel.room] = read?.savedItems ?? earlier?.forums[channel.room]
            case .wiki, .adminWiki:
                let read = wikis[channel.room].flatMap { $0.hasUnreadable ? nil : $0 }
                copy.wikis[channel.room] = read?.savedPages ?? earlier?.wikis[channel.room]
            case .calendar:
                if let read = calendars[group.room], !read.hasUnreadable {
                    let items = read.savedItems
                    copy.calendar = items
                    copy.reported = Dictionary(uniqueKeysWithValues: items.filter { !$0.reported.isEmpty }.map { ($0.id, $0.reported) })
                } else {
                    (copy.calendar, copy.reported) = (earlier?.calendar, earlier?.reported ?? [:])
                }
            case .text, .voice, .doc: break
            }
        }
        return copy
    }

    /// One save at a time, always of the latest, so an older copy never lands after a newer one.
    func saveSaved() {
        guard !closed, let store = snapshotStore, savedIsRead else { return }
        savedNeedsSaving = true
        guard savingSaved == nil else { return }
        savingSaved = Task { [weak self] in
            while let self, savedNeedsSaving, !closed {
                savedNeedsSaving = false
                let losing = savedLostAccess
                savedLostAccess = false
                let copy = GroupsSnapshot(account: inviteAccountID?.uuidString,
                                          groups: savedGroups.values.sorted { $0.room < $1.room }, names: namesToSave)
                do {
                    try await store.save(copy, key: GroupsSnapshot.key)
                    discardNamesFile()
                } catch {
                    // A locked phone can't be written to. What someone lost access to goes all the same.
                    if losing { await store.remove(key: GroupsSnapshot.key) }
                }
            }
            self?.savingSaved = nil
        }
    }
}

extension Forum {
    /// The newest topics with their replies, enough to open on.
    var savedItems: [Item] {
        let topics = items.values.filter { $0.topic == nil }.sorted { $0.date > $1.date }.prefix(100)
        let kept = Set(topics.map(\.id))
        let replies = items.values.filter { $0.topic.map(kept.contains) == true }.sorted { $0.date > $1.date }.prefix(400)
        return (topics + replies).sorted { ($0.date, $0.id.uuidString) < ($1.date, $1.id.uuidString) }
    }
}

extension Wiki {
    var savedPages: [Page] {
        pages.values.sorted { ($0.created, $0.id.uuidString) > ($1.created, $1.id.uuidString) }.prefix(200).map { $0 }
    }
}

extension GroupCalendar {
    /// What's on from two months ago.
    var savedItems: [Item] {
        let since = Date.now.addingTimeInterval(-60 * 86_400)
        return items.values.filter { ($0.post.ends ?? $0.post.begins ?? $0.created) > since && !cancelled.contains($0.id) }
            .sorted { ($0.post.begins ?? $0.created, $0.id.uuidString) < ($1.post.begins ?? $1.created, $1.id.uuidString) }
            .prefix(300).map { $0 }
    }
}
