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
    /// Who said no to a request for a doc, and when each was opened. Older copies have neither.
    var declines: [String: GroupDocAccessDecline]?
    var opened: [String: Date]?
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

    /// One row of the Docs list: enough to show it, never what's inside.
    struct Doc: Codable, Equatable, Sendable {
        var room: String
        var kind: GroupDocKind?
        var restricted: Bool
        var order: Int
        var docID: UUID?
        var title: String
        var folder: [String]
        var file: UUID?
        var folderName: String?
        var place: Double

        init(_ row: GroupDocRowItem) {
            (room, kind, restricted, order, docID) = (row.doc.room, row.doc.docKind, row.doc.restricted, row.doc.order, row.doc.docID)
            (title, folder, file, folderName, place) = (row.title, row.preview.folder, row.file, row.folderName, row.place)
        }

        /// With no access level, so nothing on the row offers to change anything.
        var row: GroupDocRowItem {
            GroupDocRowItem(
                doc: GroupDoc(room: room, docKind: kind, restricted: restricted, order: order, docID: docID),
                preview: GroupDocPreview(docID: docID, title: title, isComplete: true, isClosed: false, hasUnreadable: false, folder: folder),
                accessLevel: 0, file: file, folderName: folderName, place: place
            )
        }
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
    /// Only docs this person could open.
    var docs: [Doc]?
    /// Display only. Never reconstruct grants or management rights from these rows.
    struct AccessRow: Codable, Equatable, Sendable {
        let title: String
        let level: GroupDocAccess
        var role: GroupRole?
        var username: String?

        static func rows(_ snapshot: GroupDocAccessSnapshot) -> [Self] {
            var rows = GroupDocAccessSnapshot.roles.map {
                Self(title: $0.pluralName, level: snapshot.access(for: $0), role: $0)
            }
            rows += snapshot.customRoles.map { Self(title: $0.name, level: snapshot.access(for: $0)) }
            for person in snapshot.overrides {
                if let level = snapshot.override(for: person) {
                    rows.append(Self(title: "@" + person.username, level: level, username: person.username))
                }
            }
            return rows
        }
    }
    var accessRows: [String: [AccessRow]]?

    mutating func retainAccess(from earlier: SavedGroup?) {
        guard ownRole.manages, let rows = earlier?.accessRows else { accessRows = nil; return }
        let open = Set((docs ?? []).map(\.room))
        accessRows = rows.filter { open.contains($0.key) }
    }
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
    func rememberAccess(_ snapshot: GroupDocAccessSnapshot, in group: Group) {
        #if DEBUG
        if debugDocs { return }
        #endif
        guard !closed, let current = self.group(group.room), ownRole(in: current)?.manages == true,
              rooms.membership(in: snapshot.doc.room) == .joined, var saved = savedGroups[group.room],
              saved.ownRole.manages, saved.docs?.contains(where: { $0.room == snapshot.doc.room }) == true else { return }
        var lists = saved.accessRows ?? [:]
        lists[snapshot.doc.room] = SavedGroup.AccessRow.rows(snapshot)
        saved.accessRows = lists
        savedGroups[group.room] = saved
        saveSaved()
    }

    func forgetAccess(_ doc: GroupDoc, in group: Group) {
        guard savedGroups[group.room]?.accessRows?[doc.room] != nil else { return }
        savedGroups[group.room]?.accessRows?[doc.room] = nil
        savedLostAccess = true
        saveSaved()
    }

    func lastAccess(_ doc: GroupDoc, in group: Group) -> [SavedGroup.AccessRow]? {
        guard !closed, let saved = savedGroups[group.room], saved.ownRole.manages,
              rooms.membership(in: group.room) != .left, rooms.membership(in: doc.room) != .left,
              rooms.membership(in: doc.room) != .invited,
              isSaved(group) || self.group(group.room).flatMap({ ownRole(in: $0) })?.manages == true else { return nil }
        return saved.accessRows?[doc.room]
    }

    // MARK: Showing

    /// The Docs tab: what was read, or the saved list while it can't be read.
    func shownDocsState(of group: Group) -> GroupDocsListState {
        let state = docsLoadState[group.room]
        if let state, state.isRead { return state }
        if isSaved(group) || isNetworkDown() || rooms.unavailableReason != nil, let docs = savedGroups[group.room]?.docs {
            return docs.isEmpty ? .empty : .ready(docs.map(\.row))
        }
        return state ?? .loading
    }

    /// Whether opening a doc can't be tried. Nothing inside one is kept here.
    func docNeedsInternet(in group: Group) -> Bool {
        isSaved(group) || isNetworkDown() || rooms.unavailableReason != nil
    }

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
            found[group.room] = stillOpen(group.keeping { SavedGroup.reads($0.kind, as: group.ownRole) })
        }
        savedGroups = found
        adoptNames(mine?.names ?? [:])
        adoptDocNotes(declines: mine?.declines ?? [:], opened: mine?.opened ?? [:])
        // What went while the app was closed goes from the file too, not only from here.
        if let mine, Set(found.values.map(\.room)) != Set(mine.groups.map(\.room))
            || mine.groups.contains(where: {
                $0.channels.count != found[$0.room]?.channels.count || $0.docs?.count != found[$0.room]?.docs?.count
            }) {
            savedLostAccess = true
            saveSaved()
        }
    }

    // MARK: Keeping

    /// Without the channels and docs this person has been taken out of.
    private func stillOpen(_ saved: SavedGroup) -> SavedGroup {
        var copy = saved.keeping { rooms.membership(in: $0.room) != .left }
        copy.docs = saved.docs?.filter { rooms.membership(in: $0.room) != .left }
        copy.retainAccess(from: saved)
        return copy
    }

    /// Declines and opened dates once sat in plain settings. They move into the sealed copy.
    private func adoptDocNotes(declines: [String: GroupDocAccessDecline], opened: [String: Date]) {
        let plainDeclines = agentStore.declinedDocRequests(), plainOpened = agentStore.openedDocDates()
        docDeclinesKept = declines.merging(plainDeclines) { a, _ in a }.merging(docDeclinesKept) { _, now in now }
        docOpenedKept = opened.merging(plainOpened) { a, b in max(a, b) }.merging(docOpenedKept) { a, b in max(a, b) }
        guard !plainDeclines.isEmpty || !plainOpened.isEmpty else { return }
        agentStore.removeDocNotes()
        saveSaved()
    }

    /// Signing out takes the saved copy too, after any save already on its way.
    func eraseSaved() {
        guard let store = snapshotStore else { return }
        let saving = savingSaved
        snapshotStore = nil
        savedNeedsSaving = false
        savedIsRead = false
        savedGroups = [:]
        readForums = [:]
        (docDeclinesKept, docOpenedKept) = ([:], [:])
        agentStore.removeDocNotes()
        eraseWaiting(from: store)
        Task {
            await saving?.value
            await store.remove(key: GroupsSnapshot.key)
        }
    }

    /// Brings the saved copy in line with what was just read. A group or channel that didn't load keeps what it had,
    /// and anything this person can't open any more goes, with what was in it.
    func updateSaved() {
        #if DEBUG
        if debugDocs { return }
        #endif
        guard !closed, snapshotStore != nil, savedIsRead else { return }
        var next: [String: SavedGroup] = [:]
        for group in groups {
            let earlier = savedGroups[group.room]
            if stale.contains(group.room) {
                next[group.room] = earlier.map(stillOpen)
            } else if let role = ownRole(in: group) {
                next[group.room] = copy(of: group, as: role, earlier: earlier)
            }
        }
        for room in unresolvedRooms where next[room] == nil && !groups.contains(where: { $0.room == room }) {
            next[room] = savedGroups[room].map(stillOpen)
        }
        guard next != savedGroups else { return }
        func rooms(_ group: SavedGroup) -> [String] { [group.room] + group.channels.map(\.room) + (group.docs ?? []).map(\.room) }
        if !Set(savedGroups.values.flatMap(rooms)).isSubset(of: next.values.flatMap(rooms)) { savedLostAccess = true }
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
        copy.docs = savedDocs(of: group, earlier: earlier?.docs)
        copy.retainAccess(from: earlier)
        if case .ready(let rows) = docsLoadState[group.room], copy.accessRows != nil {
            let managed = Set(rows.filter { canManageAccess(of: $0.doc, in: group, accessLevel: $0.accessLevel) }.map(\.doc.room))
            copy.accessRows = copy.accessRows?.filter { managed.contains($0.key) }
        }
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

    /// The Docs list as it was just read, or as it was before, without any doc this person can't open now.
    private func savedDocs(of group: Group, earlier: [SavedGroup.Doc]?) -> [SavedGroup.Doc]? {
        let read: [SavedGroup.Doc]? = switch docsLoadState[group.room] {
        case .ready(let rows): rows.filter { $0.problem == nil && !$0.canRetryIncomplete }.map(SavedGroup.Doc.init)
        case .empty: []
        default: earlier
        }
        guard let read else { return nil }
        let listed = Set(group.docs.map(\.room)), removed = group.removedRooms
        let custom = customRole(in: group)
        return read.filter {
            (listed.contains($0.room) || group.listingIncomplete) && !removed.contains($0.room)
                && rooms.membership(in: $0.room) != .left && custom?.access(toDoc: $0.room) != .noAccess
        }
    }

    /// One save at a time, always of the latest, so an older copy never lands after a newer one.
    /// A channel or doc this person was removed from leaves the saved copy, with what was in it.
    func dropSaved(_ room: String, of group: String) {
        guard let saved = savedGroups[group],
              saved.channels.contains(where: { $0.room == room }) || saved.docs?.contains(where: { $0.room == room }) == true else { return }
        var copy = saved.keeping { $0.room != room }
        copy.docs = saved.docs?.filter { $0.room != room }
        copy.retainAccess(from: saved)
        savedGroups[group] = copy
        savedLostAccess = true
        saveSaved()
    }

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
                                          groups: savedGroups.values.sorted { $0.room < $1.room }, names: namesToSave,
                                          declines: docDeclinesKept, opened: docOpenedKept)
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
