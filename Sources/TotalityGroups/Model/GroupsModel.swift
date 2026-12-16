import Foundation
import Observation
import TotalityCore

/// Your groups, read from their encrypted rooms on this device.
@MainActor
@Observable
public final class GroupsModel {
    public enum Phase: Equatable { case loading, ready, unavailable(String) }

    public private(set) var phase: Phase = .loading
    public private(set) var groups: [Group] = []
    public private(set) var invites: [SharedRoomInvite] = []
    /// Channels you're in, by room.
    public private(set) var joinedChannels: Set<String> = []
    public private(set) var unread: [String: Int] = [:]
    public private(set) var ownUsername: String?
    /// People whose removal didn't finish, by group, with the channels they're still in.
    public private(set) var unfinishedRemovals: [String: [String: [String]]] = [:]
    public var notice: String?
    /// Busy making, inviting or removing; buttons wait.
    public private(set) var isWorking = false

    /// Opens a channel's chat, with its name. The app sets it, so Groups never imports Messages.
    @ObservationIgnored public var openChannel: ((String, String) -> Void)?

    private let rooms: any GroupRooms
    private var loadNumber = 0

    public init(rooms: any GroupRooms) {
        self.rooms = rooms
    }

    public func group(_ room: String) -> Group? { groups.first { $0.room == room } }

    public func ownRole(in group: Group) -> GroupRole? { group.role(of: ownUsername) }

    /// The channels of a group you can open.
    public func channels(of group: Group) -> [GroupChannel] {
        group.channels.filter { joinedChannels.contains($0.room) }
    }

    // MARK: Loading

    public func load() async {
        loadNumber += 1
        let number = loadNumber
        if let reason = rooms.unavailableReason {
            phase = .unavailable(reason)
            return
        }
        do {
            let own = await rooms.ownUsername
            var read: [Group] = []
            for room in try await rooms.groups() {
                guard let history = try? await rooms.history(of: room), let group = Group.reading(history, room: room) else { continue }
                read.append(group)
            }
            let waiting = try await rooms.invites()
            // Channel invites that came with a group are taken up here, so a channel added while you were away
            // turns up without asking twice. Only rooms the group lists, and only real channel rooms.
            var joined: Set<String> = []
            for group in read {
                for channel in group.channels {
                    switch rooms.membership(in: channel.room) {
                    case .joined:
                        joined.insert(channel.room)
                    case .invited:
                        if await rooms.isChannelRoom(channel.room), (try? await rooms.accept(channel.room)) != nil {
                            joined.insert(channel.room)
                        }
                    case .left, nil:
                        break
                    }
                }
            }
            let counts = await rooms.unreadCounts(Array(joined))
            guard number == loadNumber else { return }
            ownUsername = own
            groups = read.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            invites = waiting
            joinedChannels = joined
            unread = counts
            phase = .ready
        } catch {
            guard number == loadNumber else { return }
            if groups.isEmpty { phase = .unavailable(Self.describe(error)) } else { notice = Self.describe(error) }
        }
    }

    // MARK: Making

    /// Makes a group with its template's channels. Returns its room, or nil with `notice` saying why.
    /// If some channels couldn't be made, the group is still made, and `notice` names them.
    @discardableResult
    public func create(name typed: String, template: GroupTemplate, showStatus: Bool) async -> String? {
        guard let name = GroupNames.group(typed) else {
            notice = "Give the group a name of up to \(GroupNames.groupLimit) characters."
            return nil
        }
        guard !isWorking else { return nil }
        isWorking = true
        defer { isWorking = false }
        let room: String
        do {
            room = try await rooms.create(.group, inviting: [:])
            try await rooms.post(GroupPost.group(name: name, template: template, showStatus: showStatus).encoded(), to: room)
        } catch {
            notice = Self.describe(error)
            return nil
        }
        var missing: [String] = []
        for (index, channel) in template.channels.enumerated() {
            if await makeChannel(channel, order: index, in: room, members: [:]) == nil { missing.append("#\(channel)") }
        }
        if !missing.isEmpty {
            notice = "\(name) is made, but not \(missing.formatted(.list(type: .and))). Add \(missing.count == 1 ? "it" : "them") with + Channel."
        }
        await load()
        return room
    }

    /// Adds a channel. Only the owner makes rooms, so nobody else ever becomes a channel's permanent creator.
    @discardableResult
    public func addChannel(_ typed: String, to group: Group) async -> Bool {
        guard ownRole(in: group) == .owner else {
            notice = "Only the group's owner can add channels."
            return false
        }
        guard let name = GroupNames.channel(typed) else {
            notice = "Use letters, numbers and dashes, up to \(GroupNames.channelLimit)."
            return false
        }
        guard !group.channels.contains(where: { $0.name == name }) else {
            notice = "There's already a #\(name)."
            return false
        }
        guard !isWorking else { return false }
        isWorking = true
        defer { isWorking = false }
        // Everyone but guests is in every channel, at their level.
        let people = Dictionary(
            group.members.filter { $0.role > .guest && $0.role != .owner }.map { ($0.username, $0.role.rawValue) },
            uniquingKeysWith: { first, _ in first }
        )
        let order = (group.channels.map(\.order).max() ?? -1) + 1
        guard await makeChannel(name, order: order, in: group.room, members: people) != nil else { return false }
        await load()
        return true
    }

    private func makeChannel(_ name: String, order: Int, in group: String, members: [String: Int]) async -> String? {
        do {
            let channel = try await rooms.create(.channel, inviting: members)
            try await rooms.post(GroupPost.channel(channel, name: name, order: order).encoded(), to: group)
            return channel
        } catch {
            notice = Self.describe(error)
            return nil
        }
    }

    // MARK: People

    /// Invites someone by handle at a role. Members and admins go into every channel too; guests into none
    /// until they're added to one. Afterwards the group's details are posted again, since someone joining
    /// can't read posts from before they were invited.
    @discardableResult
    public func invite(_ typed: String, as role: GroupRole, to group: Group) async -> Bool {
        guard let own = ownRole(in: group), own.manages, own.grantable.contains(role) else {
            notice = "Only admins and the owner can invite people."
            return false
        }
        let handle = Self.handle(typed)
        guard !handle.isEmpty else { return false }
        guard !group.members.contains(where: { $0.username.lowercased() == handle }) else {
            notice = "@\(handle) is already in \(group.name)."
            return false
        }
        guard !isWorking else { return false }
        isWorking = true
        defer { isWorking = false }
        do {
            try await rooms.invite(handle, level: role.rawValue, to: group.room)
            if role > .guest {
                for channel in group.channels where joinedChannels.contains(channel.room) {
                    try await rooms.invite(handle, level: role.rawValue, to: channel.room)
                }
            }
            try await repostDetails(of: group)
        } catch {
            notice = Self.describe(error)
            await load()
            return false
        }
        await load()
        return true
    }

    /// The group's name, settings and channels, posted again for anyone who joined after them.
    private func repostDetails(of group: Group) async throws {
        try await rooms.post(GroupPost.group(name: group.name, template: group.template, showStatus: group.showStatus).encoded(), to: group.room)
        for channel in group.channels {
            try await rooms.post(GroupPost.channel(channel.room, name: channel.name, order: channel.order).encoded(), to: group.room)
        }
    }

    /// Changes someone's role in the group room and every channel they're in. A guest made a member is
    /// added to every channel.
    @discardableResult
    public func setRole(_ role: GroupRole, for member: GroupMember, in group: Group) async -> Bool {
        guard let own = ownRole(in: group), own.canChange(member.role, to: role) else {
            notice = "You can change roles only for people below you."
            return false
        }
        guard !isWorking else { return false }
        isWorking = true
        defer { isWorking = false }
        do {
            try await rooms.setLevel(role.rawValue, for: member.username, in: group.room)
            for channel in group.channels where joinedChannels.contains(channel.room) {
                let inIt = try await rooms.members(of: channel.room).contains { $0.username.lowercased() == member.username.lowercased() }
                if inIt {
                    try await rooms.setLevel(role.rawValue, for: member.username, in: channel.room)
                } else if role > .guest {
                    try await rooms.invite(member.username, level: role.rawValue, to: channel.room)
                }
            }
        } catch {
            notice = Self.describe(error)
            await load()
            return false
        }
        await load()
        return true
    }

    /// Removes someone from every channel, then the group, and checks each one took. What they wrote stays.
    /// If any room still has them, `unfinishedRemovals` says which, for Try again.
    @discardableResult
    public func remove(_ member: GroupMember, from group: Group) async -> Bool {
        guard let own = ownRole(in: group), own.canChange(member.role, to: .guest) || (own.manages && member.isInvited && member.role < own) else {
            notice = "You can remove only people below you."
            return false
        }
        guard !isWorking else { return false }
        isWorking = true
        defer { isWorking = false }
        let handle = member.username.lowercased()
        var stillIn: [String] = []
        for channel in group.channels where joinedChannels.contains(channel.room) {
            if !(await removeAndCheck(handle, from: channel.room)) { stillIn.append(channel.name) }
        }
        if stillIn.isEmpty, !(await removeAndCheck(handle, from: group.room)) { stillIn.append(group.name) }
        var unfinished = unfinishedRemovals[group.room] ?? [:]
        unfinished[handle] = stillIn.isEmpty ? nil : stillIn
        unfinishedRemovals[group.room] = unfinished.isEmpty ? nil : unfinished
        if !stillIn.isEmpty {
            notice = "@\(handle) is still in \(stillIn.map { $0 == group.name ? $0 : "#\($0)" }.formatted(.list(type: .and))). Try again."
        }
        await load()
        return stillIn.isEmpty
    }

    private func removeAndCheck(_ handle: String, from room: String) async -> Bool {
        let present = { (members: [SharedRoomMember]) in members.contains { $0.username.lowercased() == handle } }
        guard let before = try? await rooms.members(of: room) else { return false }
        if !present(before) { return true }
        try? await rooms.remove(handle, from: room)
        guard let after = try? await rooms.members(of: room) else { return false }
        return !present(after)
    }

    /// Leaves every channel and the group. The owner can't leave while they own it.
    @discardableResult
    public func leave(_ group: Group) async -> Bool {
        guard ownRole(in: group) != .owner else {
            notice = "You own \(group.name), so you can't leave it yet."
            return false
        }
        guard !isWorking else { return false }
        isWorking = true
        defer { isWorking = false }
        for channel in group.channels where joinedChannels.contains(channel.room) {
            try? await rooms.leave(channel.room)
        }
        do {
            try await rooms.leave(group.room)
        } catch {
            notice = Self.describe(error)
            await load()
            return false
        }
        await load()
        return true
    }

    // MARK: Invites to you

    public func accept(_ invite: SharedRoomInvite) async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do { try await rooms.accept(invite.room) } catch { notice = Self.describe(error) }
        await load()
    }

    public func decline(_ invite: SharedRoomInvite) async {
        do { try await rooms.leave(invite.room) } catch { notice = Self.describe(error) }
        await load()
    }

    // MARK: Settings

    /// Renames the group or changes its settings. Admins and the owner only.
    @discardableResult
    public func update(_ group: Group, name typed: String, showStatus: Bool) async -> Bool {
        guard ownRole(in: group)?.manages == true else {
            notice = "Only admins and the owner can change the group."
            return false
        }
        guard let name = GroupNames.group(typed) else {
            notice = "Give the group a name of up to \(GroupNames.groupLimit) characters."
            return false
        }
        do {
            try await rooms.post(GroupPost.group(name: name, template: group.template, showStatus: showStatus).encoded(), to: group.room)
        } catch {
            notice = Self.describe(error)
            return false
        }
        await load()
        return true
    }

    // MARK: Helpers

    static func handle(_ typed: String) -> String {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while text.hasPrefix("@") { text.removeFirst() }
        if let colon = text.firstIndex(of: ":") { text = String(text[..<colon]) }
        return text
    }

    static func describe(_ error: any Error) -> String {
        if let error = error as? SharedRoomError { return error.message }
        return "Something went wrong. Try again."
    }
}
