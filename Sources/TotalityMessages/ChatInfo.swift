import Foundation

// The info screen of a group or broadcast channel, opened from its title: who's in it, who runs it, and
// the settings only some people may change. Plain types here, so the rules test on every platform. The
// Matrix server decides what's really allowed; these only decide what to offer.

/// One person in a group or channel, with the power level the room gives them.
public struct ChatMember: Equatable, Sendable, Identifiable {
    /// Their Matrix ID.
    public let id: String
    public let level: Int
    /// Invited, and hasn't accepted yet.
    public let invited: Bool

    public init(id: String, level: Int, invited: Bool = false) {
        self.id = id
        self.level = level
        self.invited = invited
    }

    public var isOwner: Bool { level >= ChannelPower.owner }
    /// An admin the owner picked: not the owner.
    public var isAdmin: Bool { level >= ChannelPower.admin && !isOwner }

    public var role: String { isOwner ? "Owner" : isAdmin ? "Admin" : invited ? "Invited" : "Member" }
}

/// What the person looking at the info screen is offered, from their own level in the room.
public struct ChatPermissions: Equatable, Sendable {
    public let isChannel: Bool
    public let level: Int

    public init(isChannel: Bool, level: Int) {
        self.isChannel = isChannel
        self.level = level
    }

    /// A channel's name and photo are the owner's. In a group, an admin can change them too.
    public var canRename: Bool { level >= (isChannel ? ChannelPower.settings : ChannelPower.admin) }
    /// A channel is invited to by its owner and admins. In a group, any member can add people.
    public var canAddPeople: Bool { isChannel ? ChannelPower.canInvite(level: level) : true }
    /// Only the owner changes who the admins are.
    public var canManageAdmins: Bool { level >= ChannelPower.owner }
    public var isOwner: Bool { level >= ChannelPower.owner }
    /// An owner leaving would leave nobody to run the room, so the screen says so first.
    public var leaveWarning: String? {
        isOwner ? "You made this \(isChannel ? "channel" : "group"). If you leave, nobody can change its name or admins." : nil
    }
}

/// The lists on the info screen.
public enum ChatRoster {
    /// Owner first, then admins, then everyone else by name. Invited people come last.
    public static func ordered(_ members: [ChatMember], name: (String) -> String) -> [ChatMember] {
        members.sorted { a, b in
            if a.invited != b.invited { return !a.invited }
            if a.level != b.level { return a.level > b.level }
            return name(a.id).localizedCaseInsensitiveCompare(name(b.id)) == .orderedAscending
        }
    }

    /// The people who run a room: its owner and admins.
    public static func admins(_ members: [ChatMember]) -> [ChatMember] {
        members.filter { ($0.isOwner || $0.isAdmin) && !$0.invited }
    }

    /// Your own level, from the list. A room that doesn't list you gives you none.
    public static func level(of own: String?, in members: [ChatMember]) -> Int {
        members.first { $0.id == own }?.level ?? ChannelPower.follower
    }
}

/// What the info screen says. Each line is literally true.
public enum ChatInfoLabels {
    public static let groupEncrypted = "Messages are end-to-end encrypted. Only the people in this group can read them."
    public static let channelEncrypted = ChannelLabels.encrypted
    public static let groupMembersVisible = "Everyone in a group can see who else is in it."
    public static let muteDetail = "Silences this chat's alerts. Messages still arrive."
    public static let reportDetail = "Sends a report to the people who run Totality's server, with this chat's name. Messages stay encrypted, so they can't read them, and they aren't attached."
    public static func memberCount(_ count: Int) -> String { count == 1 ? "1 person" : "\(count) people" }
    public static func adminsNote(canManage: Bool) -> String {
        canManage ? "Admins can post and add people. Only you can change who they are." : "Admins can post and add people."
    }
}

/// Chats whose alerts are silenced on this phone. Totality's alerts are written on the phone, where the
/// messages are opened. The room is muted on the homeserver too (`MessagesService.setMuted`), so a busy
/// muted chat stops waking the phone and spending the push budget (N17).
@MainActor
struct MutedChats {
    let defaults: UserDefaults
    let account: String
    private var key: String { "messages.mutedChats." + account }
    private var sentKey: String { "messages.mutesSentToServer." + account }
    private var pendingKey: String { "messages.pendingUnmutes." + account }
    private var originKey: String { "messages.groupMuteOrigins." + account }

    init(account: String, defaults: UserDefaults, migrate: Bool = true) {
        self.account = account
        self.defaults = defaults
        guard migrate else { return }
        // Only the first connected account can claim this install's old preferences.
        if let legacy = defaults.stringArray(forKey: "messages.mutedChats") {
            all = all.union(legacy)
            sent = false
            defaults.removeObject(forKey: "messages.mutedChats")
        }
        defaults.removeObject(forKey: "messages.mutesSentToServer")
    }

    var all: Set<String> {
        get { Set(defaults.stringArray(forKey: key) ?? []) }
        nonmutating set { defaults.set(newValue.sorted(), forKey: key) }
    }

    var sent: Bool {
        get { defaults.bool(forKey: sentKey) }
        nonmutating set { defaults.set(newValue, forKey: sentKey) }
    }

    var pending: Set<String> {
        get { Set(defaults.stringArray(forKey: pendingKey) ?? []) }
        nonmutating set { defaults.set(newValue.sorted(), forKey: pendingKey) }
    }

    var origins: [String: String] {
        get { defaults.dictionary(forKey: originKey) as? [String: String] ?? [:] }
        nonmutating set { defaults.set(newValue, forKey: originKey) }
    }

    func set(_ room: String, muted: Bool, group: String? = nil) {
        origins[room] = muted ? group : nil
        if muted {
            pending.remove(room)
            all.insert(room)
        } else {
            pending.insert(room)
            all.remove(room)
        }
    }
}

/// Pinned and archived chats, kept on this phone like mutes. Pinned chats sit at the top. Archived chats
/// leave the list for the Archived row, and come back on their own when a new message arrives in one that
/// isn't muted, so nothing someone wants to hear about is hidden.
public enum ChatPlacement {
    static let pinnedKey = "messages.pinnedChats"
    static let archivedKey = "messages.archivedChats"
    static let deletedKey = "messages.deletedChats"
    static let unreadKey = "messages.manuallyUnreadChats"

    public static func pinned(_ defaults: UserDefaults = .standard) -> Set<String> { Set(defaults.stringArray(forKey: pinnedKey) ?? []) }
    public static func archived(_ defaults: UserDefaults = .standard) -> Set<String> { Set(defaults.stringArray(forKey: archivedKey) ?? []) }
    public static func deleted(_ defaults: UserDefaults = .standard) -> Set<String> { Set(defaults.stringArray(forKey: deletedKey) ?? []) }
    public static func manuallyUnread(_ defaults: UserDefaults = .standard) -> Set<String> { Set(defaults.stringArray(forKey: unreadKey) ?? []) }

    public static func setPinned(_ chat: String, _ on: Bool, _ defaults: UserDefaults = .standard) {
        update(pinnedKey, chat, on, defaults)
    }

    /// Marks a chat deleted locally for this account only (MSG-06). Never leaves the room or notifies others.
    public static func setDeleted(_ chat: String, _ on: Bool, _ defaults: UserDefaults = .standard,
                                  at cutoff: Date = Date()) {
        update(deletedKey, chat, on, defaults)
        let key = deletedKey + "." + chat
        if on { defaults.set(cutoff, forKey: key) } else { defaults.removeObject(forKey: key) }
        if on {
            update(pinnedKey, chat, false, defaults)
            update(archivedKey, chat, false, defaults)
            update(unreadKey, chat, false, defaults)
        }
        NotificationCenter.default.post(name: changedNotification, object: nil)
    }

    static func restoreActive(_ chats: [ChatSummary], defaults: UserDefaults) {
        let hidden = deleted(defaults)
        for chat in chats where hidden.contains(chat.id) {
            guard let deletedAt = defaults.object(forKey: deletedKey + "." + chat.id) as? Date,
                  let activity = chat.lastActivity, activity > deletedAt else { continue }
            setDeleted(chat.id, false, defaults)
        }
    }

    /// Local Unread override for swipe/menu Read/Unread toggle (MSG-34).
    public static func setManuallyUnread(_ chat: String, _ on: Bool, _ defaults: UserDefaults = .standard) {
        update(unreadKey, chat, on, defaults)
        NotificationCenter.default.post(name: changedNotification, object: nil)
    }

    /// Archiving unpins, since a pinned chat is one the person wants in front of them.
    public static let changedNotification = Notification.Name("totality.chatPlacement.changed")

    public static func setArchived(_ chat: String, _ on: Bool, _ defaults: UserDefaults = .standard) {
        update(archivedKey, chat, on, defaults)
        if on { update(pinnedKey, chat, false, defaults) }
        NotificationCenter.default.post(name: changedNotification, object: nil)
    }

    /// The main list (pinned first, otherwise in the order given) and the archived ones.
    /// A stored unread count may predate deletion. Only a later event restores the row.
    public static func arrange(
        _ chats: [ChatSummary], pinned: Set<String>, archived: Set<String>, muted: Set<String>, deleted: Set<String> = []
    ) -> (main: [ChatSummary], archived: [ChatSummary]) {
        let visible = chats.filter { !deleted.contains($0.id) }
        let isArchived = { (chat: ChatSummary) in archived.contains(chat.id) && !(chat.unread > 0 && !muted.contains(chat.id)) }
        let main = visible.filter { !isArchived($0) }
        return (main.filter { pinned.contains($0.id) } + main.filter { !pinned.contains($0.id) }, visible.filter(isArchived))
    }

    private static func update(_ key: String, _ chat: String, _ on: Bool, _ defaults: UserDefaults) {
        var chats = Set(defaults.stringArray(forKey: key) ?? [])
        if on { chats.insert(chat) } else { chats.remove(chat) }
        defaults.set(chats.sorted(), forKey: key)
    }
}

import SwiftUI

private struct ChatPlacementDefaultsKey: EnvironmentKey {
    static var defaultValue: UserDefaults { .standard }
}

extension EnvironmentValues {
    /// Per-account defaults used for chat pins and archives so two accounts sharing a room on one phone
    /// never inherit each other's placement choices (ACC-15).
    public var chatPlacementDefaults: UserDefaults {
        get { self[ChatPlacementDefaultsKey.self] }
        set { self[ChatPlacementDefaultsKey.self] = newValue }
    }
}

extension GroupMembers {
    /// Throws when adding `adding` people to a group of `current` would pass the limit.
    public static func check(current: Int, adding: Int) throws {
        let room = max(0, limit - current)
        guard adding <= room else {
            throw MessagesError.failed(room == 0
                ? "This group is full. A group can have up to \(limit) people."
                : "A group can have up to \(limit) people. There's room for \(room) more.")
        }
    }
}
