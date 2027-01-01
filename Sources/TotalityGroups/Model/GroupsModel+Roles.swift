import Foundation
import TotalityCore

/// A role to give someone: a built-in one or one the group made.
public enum GroupRoleChoice: Hashable, Sendable {
    case base(GroupRole), custom(UUID)
}

/// Custom roles (docs/groups-roles-design.md). What a role allows is posted first, encrypted, in the group's
/// room; then each room is brought in line with it. Any admin's phone can finish what another one started,
/// because it compares the rooms with the posts instead of remembering steps.
extension GroupsModel {
    // MARK: Who may

    public func customRole(in group: Group) -> GroupCustomRole? {
        guard !isSaved(group) else { return nil }
        return group.members.first { $0.username.lowercased() == ownUsername?.lowercased() && !$0.isInvited }?.customRole
    }

    /// The owner and admins who haven't opened a Totality that understands custom roles. Until there are none,
    /// nobody can make or change a role: an older admin app would undo levels it doesn't know. Someone only invited
    /// can't answer yet, see `holdBackInvitedAdmins`.
    public func rolesWait(for group: Group) -> [GroupMember] {
        group.members.filter { $0.role.manages && !$0.isInvited && !group.roles.supports.contains($0.username.lowercased()) }
    }

    public func canEditRoles(in group: Group) -> Bool {
        ownRole(in: group)?.manages == true && !group.roles.isIncomplete && !group.listingIncomplete && rolesWait(for: group).isEmpty
    }

    /// Whether an admin's phone has found the room just as this person's role says. Until then the room may still
    /// allow more, so nothing says otherwise.
    public func isSettled(_ channel: GroupChannel, in group: Group) -> Bool {
        guard customRole(in: group) != nil, let ownUsername else { return true }
        return group.roles.isConfirmed(channel.room, for: ownUsername)
    }

    public func isSettled(_ kind: ChannelKind, in group: Group) -> Bool {
        group.channels.first { $0.kind == kind }.map { isSettled($0, in: group) } ?? true
    }

    /// Only you have joined, and you may ask others. Never said of a group that hasn't been read whole.
    func isJustYou(_ group: Group) -> Bool {
        !isSaved(group) && !group.listingIncomplete && canInvite(to: group)
            && group.members.filter { !$0.isInvited }.count == 1
    }

    public func canInvite(to group: Group) -> Bool {
        ownRole(in: group)?.manages == true || (customRole(in: group)?.people ?? .neither) != .neither
    }

    /// Someone with a custom role removes only people the server puts below them.
    public func canRemove(_ member: GroupMember, from group: Group) -> Bool {
        if ownRole(in: group)?.manages == true { return ownRole(in: group)!.canChange(member.role, to: .guest) }
        return customRole(in: group)?.people == .inviteAndRemove && member.role < .admin
            && member.customRole?.people != .inviteAndRemove && member.username.lowercased() != ownUsername?.lowercased()
    }

    /// The owner's phone makes a channel itself. Anyone else asks it to, which only a group with roles has.
    public func canAddChannels(in group: Group) -> Bool {
        ownRole(in: group) == .owner || (!group.roles.list.isEmpty && canRenameChannels(in: group))
    }

    public func canRenameChannels(in group: Group) -> Bool {
        ownRole(in: group)?.manages == true || customRole(in: group)?.addsChannels == true
    }

    /// Whether this person's role lets them open a channel. Its name shows either way.
    public func opens(_ channel: GroupChannel, in group: Group) -> Bool {
        customRole(in: group)?.access(toChannel: channel.room) != .noAccess
    }

    /// Whether this person may add to a channel, forum, calendar or wiki. The server refuses them if not.
    public func canPost(in channel: GroupChannel, of group: Group) -> Bool {
        !isSaved(group) && customRole(in: group).map { $0.access(toChannel: channel.room) == .post } ?? true
    }

    public func canPost(to kind: ChannelKind, in group: Group) -> Bool {
        group.channels.first { $0.kind == kind }.map { canPost(in: $0, of: group) } ?? true
    }

    // MARK: Changing roles

    /// The group as it is now, if this person may change its roles. Says why not otherwise.
    private func rolesGroup(_ shown: Group) async -> Group? {
        guard let group = await current(shown) else { return nil }
        guard !closed, !stale.contains(group.room), ownRole(in: group)?.manages == true else {
            notice = "Only the owner and admins can change roles."
            return nil
        }
        guard canEditRoles(in: group) else {
            let waiting = rolesWait(for: group).map { "@\($0.username)" }
            notice = waiting.isEmpty ? "This phone can’t read all of \(group.name)’s roles yet."
                : "\(waiting.formatted(.list(type: .and))) \(waiting.count == 1 ? "needs" : "need") to open the latest Totality first."
            return nil
        }
        return group
    }

    /// The group once a post of ours shows in it. A post can take a moment to come back to this phone.
    func group(_ shown: Group, showing isThere: (GroupRoles) -> Bool) async -> Group? {
        for attempt in 1...4 {
            guard let now = await current(shown), !closed else { return nil }
            if isThere(now.roles) { return now }
            if attempt < 4 { try? await Task.sleep(for: renameRecheck * attempt) }
        }
        return nil
    }

    /// Asks the owner's and admins' phones whether they understand roles. Sent only when one of them opens the
    /// roles page, so a group that doesn't use roles never hears of them.
    public func askAboutRoles(in shown: Group) async {
        guard !closed, let group = self.group(shown.room), ownRole(in: group)?.manages == true, !stale.contains(group.room),
              !rolesWait(for: group).isEmpty || group.roles.isIncomplete,
              announcedRoles.insert("ask " + group.room).inserted else { return }
        do {
            try await rooms.post(GroupPost.rolesAsked(UUID()).encoded(), to: group.room)
        } catch {
            announcedRoles.remove("ask " + group.room)
            return
        }
        await load()
        await settleRoles()
    }

    /// `original` is the role as the person saw it when they began, so nobody undoes a change they never saw.
    @discardableResult
    public func saveRole(_ role: GroupCustomRole, replacing original: GroupCustomRole? = nil, in shown: Group) async -> Bool {
        guard !isWorking, let group = await rolesGroup(shown), !isWorking else { return false }
        guard !group.roles.deleted.contains(role.id), original == nil || group.roles.role(role.id) == original else {
            notice = group.roles.role(role.id) == nil ? "Someone else deleted \(original?.name ?? role.name)."
                : "Someone else just changed \(original?.name ?? role.name). Open it again to see it as it is now."
            return false
        }
        guard let name = GroupNames.role(role.name),
              !group.roles.list.contains(where: { $0.id != role.id && $0.name.lowercased() == name.lowercased() }) else {
            notice = "Choose a name of up to \(GroupNames.roleLimit) characters that no other role has."
            return false
        }
        guard group.roles.role(role.id) != nil || group.roles.list.count < GroupRoles.limit else {
            notice = "A group can have \(GroupRoles.limit) roles."
            return false
        }
        var role = role
        role.name = name
        if case .role(let id) = role.joinAs, group.roles.role(id).map({ $0.people != .neither }) ?? true { role.joinAs = .member }
        role = role.tidied(for: group)
        // Every role has to fit in the one post that brings someone new up to date.
        let size = (group.roles.list.filter { $0.id != role.id } + [role]).reduce(0) { $0 + ((try? JSONEncoder().encode($1).count) ?? 0) }
        guard size <= 24_000 else {
            notice = "These roles have too many channels and docs that differ. Change some back to the default."
            return false
        }
        guard await holdBackInvitedAdmins(in: group), !isWorking else { return false }
        isWorking = true
        defer { isWorking = false }
        do {
            // A role that can invite is never what someone invited by a role gets, or they could pass it on.
            if role.people != .neither {
                for var other in group.roles.list where other.joinAs == .role(role.id) {
                    other.joinAs = .member
                    try await rooms.post(GroupPost.role(other, version: group.roles.versions[other.id] ?? 0).encoded(), to: group.room)
                }
            }
            try await rooms.post(GroupPost.role(role, version: group.roles.versions[role.id] ?? 0).encoded(), to: group.room)
        } catch {
            notice = Self.describe(error)
            return false
        }
        guard let saved = await self.group(group, showing: { $0.role(role.id) == role }) else {
            if notice == nil { notice = "\(role.name) didn’t change. Someone else may have changed it just now. Try again." }
            return false
        }
        // For anyone who joined after the roles were made. Without it they'd only miss the names.
        try? await rooms.post(GroupPost.snapshot(of: saved).encoded(), to: group.room)
        return await settle(saved, title: "Changing \(role.name)")
    }

    /// Before a group's first role: someone invited as an admin whose phone hasn't said it understands roles comes in
    /// as a Member instead. Only the owner can change an admin's invitation.
    private func holdBackInvitedAdmins(in group: Group) async -> Bool {
        guard group.roles.list.isEmpty else { return true }
        let pending = group.members.filter { $0.role == .admin && $0.isInvited && !group.roles.supports.contains($0.username.lowercased()) }
        guard !pending.isEmpty else { return true }
        let names = pending.map { "@\($0.username)" }.formatted(.list(type: .and))
        guard ownRole(in: group) == .owner else {
            notice = "\(names) \(pending.count == 1 ? "is" : "are") still invited as an admin, so only @\(group.owner ?? "the owner") can make the first role."
            return false
        }
        for person in pending {
            guard await setRole(.member, for: person, in: group) else { return false }
        }
        notice = "\(names) will join as a Member. Make them an admin once they’ve opened the latest Totality."
        return true
    }

    /// Someone new to the group starts without a role from before, or one from an invitation that never went.
    func endEarlierRole(of handle: String, in group: Group) async throws {
        if group.roles.assigned[handle] != nil { try await rooms.post(GroupPost.roleAssigned(nil, to: handle).encoded(), to: group.room) }
        if group.roles.adding[handle] != nil { try await rooms.post(GroupPost.memberInvited(handle).encoded(), to: group.room) }
    }

    /// Nobody is let into anything while this phone can't tell what their role keeps closed.
    func canReadRoles(of group: Group) -> Bool {
        guard group.roles.isIncomplete else { return true }
        notice = "This phone can’t read all of \(group.name)’s roles yet."
        return false
    }

    /// Moves everyone who has the role to another, then deletes it.
    @discardableResult
    public func deleteRole(_ role: GroupCustomRole, movingTo choice: GroupRoleChoice, in shown: Group) async -> Bool {
        guard choice != .custom(role.id), let group = await rolesGroup(shown) else { return false }
        for member in group.members where member.customRole?.id == role.id {
            guard await give(choice, to: member, in: group) else { return false }
        }
        guard !isWorking else { return false }
        isWorking = true
        defer { isWorking = false }
        do {
            for handle in Set(group.roles.assigned.keys).union(group.roles.adding.keys).sorted()
            where group.roles.isGiven(role.id, to: handle) && !group.members.contains(where: { $0.username.lowercased() == handle }) {
                try await endEarlierRole(of: handle, in: group)
            }
            for var other in group.roles.list where other.joinAs == .role(role.id) {
                other.joinAs = .member
                try await rooms.post(GroupPost.role(other, version: group.roles.versions[other.id] ?? 0).encoded(), to: group.room)
            }
            try await rooms.post(GroupPost.roleRemoved(role.id).encoded(), to: group.room)
        } catch {
            notice = Self.describe(error)
            return false
        }
        guard let left = await self.group(group, showing: { $0.role(role.id) == nil }) else {
            if notice == nil { notice = "Someone was just given \(role.name). Try again." }
            return false
        }
        return await settle(left, title: "Deleting \(role.name)")
    }

    /// Gives someone a role of either kind. Only for people below you, so never yourself.
    @discardableResult
    public func give(_ choice: GroupRoleChoice, to shown: GroupMember, in shownGroup: Group) async -> Bool {
        guard case .custom(let id) = choice else {
            guard case .base(let role) = choice else { return false }
            return await setRole(role, for: shown, in: shownGroup)
        }
        guard !isWorking, let group = await rolesGroup(shownGroup), !isWorking else { return false }
        let handle = shown.username.lowercased()
        guard let role = group.roles.role(id), let member = group.members.first(where: { $0.username.lowercased() == handle }),
              let own = ownRole(in: group), own.canChange(member.role, to: .member) else {
            notice = "You can change roles only for people below you."
            return false
        }
        do {
            try await rooms.post(GroupPost.roleAssigned(id, to: handle).encoded(), to: group.room)
        } catch {
            notice = Self.describe(error)
            return false
        }
        // An admin becomes a Member first, which also takes them out of what only admins open. The role is
        // already posted, so they're never shown as holding more than it gives.
        if member.role == .admin, !(await setRole(.member, for: member, in: group, keepingCustomRole: true)) { return false }
        isWorking = true
        defer { isWorking = false }
        guard let updated = await self.group(group, showing: { $0.assigned[handle] == id }) else {
            if notice == nil { notice = "Couldn’t confirm @\(member.username)’s role. Try again." }
            return false
        }
        return await settle(updated, title: "Giving @\(member.username) \(role.name)")
    }

    // MARK: What a custom role lets someone do

    /// Asks for someone to be invited. An admin's phone invites them, with their role: the server lets nobody
    /// else, because an invitation alone would bring back whatever level the person had before.
    @discardableResult
    public func inviteWithRole(_ typed: String, to shown: Group) async -> Bool {
        guard !isWorking, let group = await current(shown), !isWorking else { return false }
        let handle = Self.handle(typed)
        guard !handle.isEmpty, let own = customRole(in: group), own.people != .neither, !stale.contains(group.room) else {
            notice = "Your role can’t invite people."
            return false
        }
        guard !group.members.contains(where: { $0.username.lowercased() == handle }) else {
            notice = "@\(handle) is already in \(group.name)."
            return false
        }
        guard !group.roles.invited.contains(where: { $0.username == handle }) else {
            notice = "@\(handle) is already waiting for an admin."
            return false
        }
        guard group.members.count < GroupLimits.maxMembers else {
            notice = "This group is full (\(GroupLimits.maxMembers) people)."
            return false
        }
        guard group.roles.invited.count(where: { $0.by == ownUsername?.lowercased() }) < GroupRoles.requestsEach else {
            notice = "\(GroupRoles.requestsEach) people you invited are still waiting for an admin."
            return false
        }
        isWorking = true
        defer { isWorking = false }
        do {
            try await rooms.post(GroupPost.memberInvited(handle).encoded(), to: group.room)
        } catch {
            notice = Self.describe(error)
            return false
        }
        await load()
        return true
    }

    /// An admin won't invite someone who was asked for.
    public func dismissInvite(_ invite: GroupRoleInvite, in group: Group) async {
        guard ownRole(in: group)?.manages == true else { return }
        do {
            try await endEarlierRole(of: invite.username, in: group)
            try await rooms.post(GroupPost.memberInvited(invite.username).encoded(), to: group.room)
        } catch { notice = Self.describe(error) }
        await load()
    }

    /// Takes someone out of the group and every channel this person can. Docs, and channels they only read,
    /// wait for an admin's phone; the server allows nobody else.
    @discardableResult
    public func removeWithRole(_ shown: GroupMember, from shownGroup: Group) async -> Bool {
        guard !isWorking, let group = await current(shownGroup), !isWorking else { return false }
        let handle = shown.username.lowercased()
        guard let member = group.members.first(where: { $0.username.lowercased() == handle }), canRemove(member, from: group) else {
            notice = "Your role can’t remove @\(shown.username)."
            return false
        }
        isWorking = true
        defer { isWorking = false }
        do {
            try await rooms.post(GroupPost.memberRemoved(handle).encoded(), to: group.room)
        } catch {
            notice = Self.describe(error)
            return false
        }
        for channel in channels(of: group) where canPost(in: channel, of: group) {
            _ = await removeAndCheck(handle, from: channel.room)
        }
        guard await removeAndCheck(handle, from: group.room) else {
            notice = "@\(member.username) is still in \(group.name). Try again."
            await load()
            return false
        }
        await load()
        return true
    }

    /// Asks the owner's phone for a channel. Only it makes rooms, so a channel's creator is always the owner.
    @discardableResult
    public func requestChannel(_ typed: String, access: [UUID: RoleChannelAccess] = [:], in shown: Group) async -> Bool {
        guard !isWorking, let group = await current(shown), !isWorking else { return false }
        guard canAddChannels(in: group) else {
            notice = "Your role can’t add channels."
            return false
        }
        guard let name = GroupNames.channel(typed) else {
            notice = "Use letters, numbers and dashes, up to \(GroupNames.channelLimit) characters."
            return false
        }
        guard !group.channels.contains(where: { $0.kind == .text && $0.name == name }), !group.roles.requests.contains(where: { $0.name == name }) else {
            notice = "A channel named \(name) already exists."
            return false
        }
        isWorking = true
        defer { isWorking = false }
        do {
            let changed = Dictionary(uniqueKeysWithValues: access.map { ($0.key.uuidString, $0.value) })
            try await rooms.post(GroupPost.channelRequest(UUID(), name: name, access: changed).encoded(), to: group.room)
        } catch {
            notice = Self.describe(error)
            return false
        }
        await load()
        return true
    }

    public func canCancel(_ request: GroupChannelRequest, in group: Group) -> Bool {
        ownRole(in: group) == .owner || request.by == ownUsername?.lowercased()
    }

    public func cancelChannelRequest(_ request: GroupChannelRequest, in group: Group) async {
        guard canCancel(request, in: group) else { return }
        do { try await rooms.post(GroupPost.channelRequestDone(request.id).encoded(), to: group.room) }
        catch { notice = Self.describe(error) }
        await load()
    }

    // MARK: Bringing the rooms in line

    public func retryRoles(in shown: Group) async {
        guard !isWorking, let group = await current(shown), !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        triedRoleInvites = [:]
        _ = await settle(group, title: roleWork[group.room]?.title ?? "Finishing role changes")
    }

    /// Runs after each load in the app: says this phone understands roles when that's asked or the group has some,
    /// and on the owner's and admins' phones finishes whatever is left. Does nothing in a group where nobody has
    /// opened the roles page.
    public func settleRoles() async {
        guard !closed, phase == .ready, !settlingRoles else { return }
        settlingRoles = true
        defer { settlingRoles = false }
        let announced = announcedRoles.count
        for shown in groups where !stale.contains(shown.room) && shown.handover?.isCopying(at: .now) != true {
            guard !closed, !isWorking, let own = ownUsername?.lowercased(), let role = ownRole(in: shown) else { continue }
            if role.manages, let ask = shown.roles.ask, !shown.roles.answered.contains(own), !announcedRoles.contains(ask.uuidString) {
                if (try? await rooms.post(GroupPost.supports([GroupRoles.feature, GroupHandover.feature]).encoded(), to: shown.room)) != nil {
                    announcedRoles.insert(ask.uuidString)
                    // An admin who joined later can't read anything from before they came.
                    if role == .owner, !shown.listingIncomplete, !shown.roles.isIncomplete {
                        try? await rooms.post(GroupPost.snapshot(of: shown).encoded(), to: shown.room)
                    }
                }
            } else if !shown.roles.list.isEmpty, !shown.roles.supports.contains(own), !announcedRoles.contains(shown.room) {
                if (try? await rooms.post(GroupPost.supports([GroupRoles.feature, GroupHandover.feature]).encoded(), to: shown.room)) != nil {
                    announcedRoles.insert(shown.room)
                }
            }
            guard role.manages, !shown.listingIncomplete, !shown.roles.isIncomplete, shown.roles.everExisted else { continue }
            if role == .owner {
                for request in shown.roles.requests { await make(request, in: shown) }
            }
            // While something waits for another phone, only the rooms can say whether it's been done.
            guard !isWorking, let group = self.group(shown.room), roleWork[group.room] != nil || owedRoleSteps[group.room] != nil
                    || settledRoles[group.room] != Self.state(of: group) else { continue }
            _ = await settle(group, title: "Finishing role changes", isQuiet: true)
        }
        if announcedRoles.count > announced { await load() }
    }

    private func make(_ request: GroupChannelRequest, in group: Group) async {
        if group.channels.contains(where: { $0.kind == .text && $0.name == request.name }) {
            try? await rooms.post(GroupPost.channelRequestDone(request.id).encoded(), to: group.room)
            await load()
            return
        }
        let access = Dictionary(request.access.compactMap { key, value in UUID(uuidString: key).map { ($0, value) } }, uniquingKeysWith: { a, _ in a })
        _ = await addChannel(request.name, to: group, roleAccess: access, request: request.id)
    }

    /// Everything the rooms depend on, so a group that's already right isn't checked again at every refresh.
    private static func state(of group: Group) -> Int {
        var hasher = Hasher()
        hasher.combine(standing(of: group))
        hasher.combine(group.roles.invited)
        hasher.combine(group.roles.adding)
        hasher.combine(group.roles.removed)
        return hasher.finalize()
    }

    /// What decides who may do what. If it isn't the same as when a check began, the check starts over.
    private struct Standing: Hashable {
        let revision: Int
        let people: Set<GroupMember>
        let channels: Set<String>
        let docs: Set<GroupDoc>
        let docDefault: GroupDocAccess
    }

    private static func standing(of group: Group) -> Standing {
        // Someone joining changes nothing about what they may do.
        let people = group.members.filter { group.roles.removed[$0.username.lowercased()] == nil }.map { GroupMember(username: $0.username, role: $0.role, customRole: $0.customRole) }
        return Standing(revision: group.roles.revision, people: Set(people), channels: Set(group.channels.map(\.room)),
                        docs: Set(group.docs), docDefault: group.docDefault)
    }

    private enum RoleRoom {
        case channel(GroupChannel), doc(GroupDoc)
        var id: String {
            switch self {
            case .channel(let channel): channel.room
            case .doc(let doc): doc.room
            }
        }
    }

    /// The group changed on another phone while this one was bringing its rooms in line.
    private struct RolesChanged: Error {}

    /// Compares every room with the group's roles and changes what differs. Returns true when everything this
    /// phone may change is done, even if something still waits for another phone.
    /// `isQuiet` leaves out how far it's got, for the check after each load.
    func settle(_ shown: Group, title: String, isQuiet: Bool = false) async -> Bool {
        var group = shown
        for _ in 1...3 {
            do {
                return try await settleOnce(group, title: title, isQuiet: isQuiet)
            } catch {
                // Whatever was being given may have been taken back, so it's worked out again from the start.
                guard !closed, let now = await current(shown) else { return false }
                group = now
            }
        }
        settledRoles[shown.room] = nil
        roleWork[shown.room] = GroupRoleWork(title: title, phase: .failed("\(shown.name) changed on another phone meanwhile."))
        return false
    }

    private func latest(_ room: String) async throws -> Group {
        guard let group = readGroup(try await rooms.historyForAccessCheck(of: room), room: room),
              !group.listingIncomplete, !group.roles.isIncomplete else { throw SharedRoomError.notAllowed }
        return group
    }

    private func settleOnce(_ shown: Group, title: String, isQuiet: Bool) async throws -> Bool {
        guard !closed, let own = ownRole(in: shown), own.manages, !shown.listingIncomplete, !shown.roles.isIncomplete else { return false }
        let mine = own.rawValue
        var group = shown
        var failures: [String] = []
        var waitingChannels = 0, waitingDocs = 0, waitingPeople: Set<String> = [], waitingInvites: [String] = []

        // The group's own room first: it says who is a Member, and what everyone else is compared with.
        let start: Standing
        do {
            group = try await latest(shown.room)
            if !group.roles.invited.isEmpty || !group.roles.adding.isEmpty {
                waitingInvites = try await sendInvitations(in: group, mine: mine)
                group = try await latest(shown.room)
            }
            var power = try await rooms.power(of: group.room)
            let plan = GroupRolePlan.groupRoom(power.members.map(group.member), levels: Self.occupants(power), rules: power.rules, roles: group.roles, mine: mine)
            if !plan.change.isEmpty {
                try await rooms.change(plan.change, in: group.room)
                group = try await latest(shown.room)
                power = try await rooms.power(of: group.room)
            }
            let left = GroupRolePlan.groupRoom(power.members.map(group.member), levels: Self.occupants(power), rules: power.rules, roles: group.roles, mine: mine)
            guard left.change.isEmpty else { throw SharedRoomError.failed("The server didn’t take the change.") }
            // Taken from the room itself: what just changed may not have reached this phone's history yet.
            group.members = power.members.map(group.member)
            start = Self.standing(of: group)
        } catch {
            settledRoles[shown.room] = nil
            roleWork[shown.room] = GroupRoleWork(title: title, phase: .failed(Self.describe(error)))
            return false
        }
        func checkNothingChanged() async throws {
            let now = try await latest(group.room)
            guard Self.standing(of: now) == start else { throw RolesChanged() }
        }

        // Every room the group lists, whether or not this phone can look at it. A database's editors' views follow
        // the database.
        let open = Set(channels(of: group).map(\.room) + docs(of: group).map(\.room))
        let listed = group.channels.filter { $0.kind != .adminWiki }.map(RoleRoom.channel)
            + group.docs.filter { $0.docKind?.isCompanion != true }.map(RoleRoom.doc)
        let list = listed.filter { open.contains($0.id) }
        let unseen = listed.filter { !open.contains($0.id) && group.roles.confirmed[$0.id] != group.roles.revision }
        var settled: [String] = []
        // A doc's own list isn't in the group's room, so it's compared on its own.
        var lists: [String: GroupDocGrants] = [:]
        func checkList(of doc: GroupDoc) async throws {
            guard doc.restricted else { return }
            guard try await readDoc(doc, in: group).grants == lists[doc.room] else { throw RolesChanged() }
        }
        var touchedDatabase = false
        /// An admin's phone only took out someone who's gone. Bringing the views in line would take out people whose own
        /// change still waits for the owner's phone.
        func reopenViews() async {
            if own == .owner { _ = await syncEditorViews(after: true, in: group) } else { await releaseEditorViews(in: group) }
        }
        if !isQuiet { roleWork[group.room] = GroupRoleWork(title: title, phase: .changing(done: 0, total: list.count)) }

        for (index, room) in list.enumerated() {
            guard !closed else { return false }
            do {
                var grants: GroupDocGrants?
                var firstOrOwners = false
                if case .doc(let doc) = room, doc.restricted {
                    let state = try await readDoc(doc, in: group)
                    (grants, firstOrOwners) = (state.grants, state.grantsAreFirstOrOwners)
                    lists[doc.room] = grants
                }
                func plan(_ power: GroupRoomPower) -> GroupRolePlan {
                    switch room {
                    case .channel(let channel):
                        .channel(channel.room, roster: group.members, occupants: Self.occupants(power), rules: power.rules, roles: group.roles, mine: mine)
                    case .doc(let doc):
                        .doc(doc, roster: group.members, occupants: Self.occupants(power), grants: grants, docDefault: group.docDefault, roles: group.roles, mine: mine,
                             raises: { group.ownerRaises($0, in: doc, grantsAreFirstOrOwners: firstOrOwners) })
                    }
                }
                let power = try await rooms.power(of: room.id)
                // Only the owner's phone decides who's in a doc, and in the editors' views that follow it. Someone removed from
                // the whole group is the exception: any admin's phone takes them out at once.
                var isMine = true
                if case .doc = room, own != .owner { isMine = false }
                func leaving(_ plan: GroupRolePlan) -> [String] { plan.remove.filter { isMine || group.roles.removed[$0] != nil } }
                let todo = plan(power)
                var isDone = true
                if !todo.isSettled, isMine || !leaving(todo).isEmpty {
                    if case .doc(let doc) = room { try await checkList(of: doc) }
                    if case .doc(let doc) = room, doc.docKind == .database {
                        touchedDatabase = true
                        let now = Self.occupants(power)
                        let losing = Set(leaving(todo)).union(isMine ? todo.change.users.filter { $0.value < now[$0.key] ?? 0 }.map(\.key) : [])
                        if !(await closeEditorViews(of: doc, to: { losing.contains($0.username.lowercased()) }, in: group)) {
                            throw SharedRoomError.failed("A database’s editors’ views haven’t changed.")
                        }
                    }
                    // Taking away comes first, so stopping half way never leaves someone with more than before.
                    for handle in leaving(todo) { _ = await takeOut(handle, from: room.id, in: group) }
                    if isMine {
                        // Nobody gets anything on the strength of a role that has just been changed or taken back.
                        if todo.opens {
                            try await checkNothingChanged()
                            if case .doc(let doc) = room { try await checkList(of: doc) }
                        }
                        try await apply(todo, in: room, group: group)
                    }
                }
                if !todo.isSettled {
                    let left = plan(try await rooms.power(of: room.id))
                    if !left.isSettled {
                        isDone = false
                        if own != .owner, left.isEmpty || (!isMine && leaving(left).isEmpty) {
                            if case .doc = room { waitingDocs += 1 } else { waitingChannels += 1 }
                            waitingPeople.formUnion(left.people)
                        } else {
                            failures.append(Self.unfinished(left, in: room))
                        }
                    }
                }
                try await finishSteps(in: room, group: group)
                if isDone { settled.append(room.id) }
            } catch is RolesChanged {
                await releaseEditorViews(in: group)
                throw RolesChanged()
            } catch {
                failures.append(Self.describe(error))
            }
            if !isQuiet { roleWork[group.room] = GroupRoleWork(title: title, phase: .changing(done: index + 1, total: list.count)) }
        }

        // People someone with a custom role removed: out of what's no longer listed too, then marked done.
        for handle in group.roles.removed.keys.sorted() {
            var isOut = unchecked(in: group).isEmpty && uncheckedRetired(in: group).isEmpty && uncheckedDocsForRemoval(in: group).isEmpty
            for room in retiredChannels(of: group).map(\.room) + retiredDocs(of: group).map(\.room) + channels(of: group).map(\.room) + docs(of: group).map(\.room) {
                if !(await takeOut(handle, from: room, in: group)) { isOut = false }
            }
            if isOut { isOut = await removeAndCheck(handle, from: group.room) }
            if isOut { try? await rooms.post(GroupPost.memberRemoved(handle).encoded(), to: group.room) }
            else { failures.append("@\(handle) may still be in some channels or docs.") }
        }
        // An invitation that has been settled some other way.
        for step in owedRoleSteps[group.room] ?? [] where step.hasPrefix(Self.sentStep) {
            let handle = step.dropFirst(Self.sentStep.count).prefix { $0 != " " }
            if group.roles.adding[String(handle)] == nil { paid(step, in: group.room) }
        }
        // Key changes still owed in rooms the group no longer lists.
        for step in owedRoleSteps[group.room] ?? [] where step.hasPrefix(Self.rotateStep) {
            let room = String(step.dropFirst(Self.rotateStep.count))
            // Only having left is sure to mean nothing is sent there with the old key.
            if rooms.membership(in: room) != .left, (try? await rooms.rotateSession(in: room)) == nil {
                failures.append("A channel or doc still needs a new key.")
            } else { paid(step, in: group.room) }
        }
        if !group.roles.adding.isEmpty { owe(Self.groupStep, in: group.room) }
        if owedRoleSteps[group.room]?.contains(Self.groupStep) == true {
            do {
                try await repostDetails(of: group, includeAdmins: false)
                paid(Self.groupStep, in: group.room)
            } catch { failures.append(Self.describe(error)) }
        }

        do {
            try await checkNothingChanged()
            for case .doc(let doc) in list where settled.contains(doc.room) { try await checkList(of: doc) }
        } catch is RolesChanged {
            await releaseEditorViews(in: group)
            throw RolesChanged()
        } catch {
            // Without that last look nothing is said to be right, here or to anyone else.
            if touchedDatabase { await reopenViews() }
            settledRoles[group.room] = nil
            roleWork[group.room] = GroupRoleWork(title: title, phase: .failed(Self.describe(error)))
            await load()
            return false
        }
        let isDone = failures.isEmpty && waitingChannels + waitingDocs == 0 && unseen.isEmpty
        if isDone {
            for handle in group.roles.adding.keys.sorted() where group.members.contains(where: { $0.username.lowercased() == handle }) {
                try? await rooms.post(GroupPost.memberInvited(handle).encoded(), to: group.room)
            }
            // Out of everything, so now they're a Guest. The server's new level is what ends their role.
            for handle in group.roles.lowering.sorted() where group.members.contains(where: { $0.username.lowercased() == handle }) {
                do { try await rooms.setLevel(GroupRole.guest.rawValue, for: handle, in: group.room) }
                catch { failures.append("@\(handle) isn’t a Guest yet.") }
            }
        }
        // Others can't look at every room, so this phone tells them which ones it found right.
        let news = settled.filter { group.roles.confirmed[$0] != group.roles.revision }
        if !news.isEmpty { try? await rooms.post(GroupPost.rolesSettled(news, revision: group.roles.revision).encoded(), to: group.room) }
        if touchedDatabase { await reopenViews() }

        let owner = group.owner ?? "the owner"
        if let first = failures.first {
            roleWork[group.room] = GroupRoleWork(title: title, phase: .failed(failures.count == 1 ? first : "\(first) And \(failures.count - 1) more."))
        } else if waitingChannels + waitingDocs > 0 {
            let places = [waitingChannels > 0 ? "\(waitingChannels) \(waitingChannels == 1 ? "channel" : "channels")" : nil,
                          waitingDocs > 0 ? "\(waitingDocs) \(waitingDocs == 1 ? "doc" : "docs")" : nil].compactMap { $0 }.formatted(.list(type: .and))
            let people = waitingPeople.sorted().map { "@\($0)" }.formatted(.list(type: .and))
            roleWork[group.room] = GroupRoleWork(title: "Waiting for @\(owner)’s phone", phase: .waiting(
                "\(people) \(waitingPeople.count == 1 ? "keeps" : "keep") the old access to \(places) until @\(owner) opens Totality."))
        } else if !unseen.isEmpty {
            roleWork[group.room] = GroupRoleWork(title: own == .owner ? "Not finished" : "Waiting for @\(owner)’s phone", phase: .waiting(
                "This phone can’t check \(unseen.count) \(unseen.count == 1 ? "channel or doc" : "channels and docs")\(own == .owner ? " yet." : ". @\(owner)’s can.")"))
        } else if !waitingInvites.isEmpty {
            roleWork[group.room] = GroupRoleWork(title: "Waiting for @\(owner)’s phone", phase: .waiting(
                "\(waitingInvites.map { "@\($0)" }.formatted(.list(type: .and))) used to be an admin, so only @\(owner) can invite them."))
        } else {
            roleWork[group.room] = nil
        }
        // What was checked, not what the group has become since.
        settledRoles[group.room] = failures.isEmpty ? Self.state(of: group) : nil
        await load()
        return failures.isEmpty
    }

    // MARK: Invitations asked for

    /// Sends the invitations people with a custom role asked for. Each is sent once: it's posted with the person's
    /// last membership event first, so whichever phone looks next can tell one that never went from one that was
    /// used. Returns those only the owner's phone can send.
    private func sendInvitations(in group: Group, mine: Int) async throws -> [String] {
        var ownersOnly: [String] = []
        func finish(_ handle: String) async throws { try await rooms.post(GroupPost.memberInvited(handle).encoded(), to: group.room) }
        /// The role an invitation came with is theirs once the server has taken that very invitation. Being here isn't
        /// enough: someone else may have let them in. Only the phone that sent it knows its event, so any other ends it,
        /// and they stay what the room says they are.
        func keepRole(_ adding: GroupRoleAdding, _ handle: String, sentNow: Bool = false) async throws {
            guard adding.isInvitation, case .role(let id) = adding.joinAs, group.roles.assigned[handle] != id else { return }
            let sent = Self.sentStep + handle + " "
            var isTheirs = sentNow
            if !sentNow, let event = try await rooms.lastMembershipEvent(of: handle, in: group.room) {
                isTheirs = owedRoleSteps[group.room]?.contains(sent + event) == true
            }
            // The role may have been changed since. One that lets people invite or remove is never given this way.
            if isTheirs { isTheirs = try await latest(group.room).roles.role(id)?.people == .neither }
            if isTheirs {
                try await rooms.post(GroupPost.roleAssigned(id, to: handle).encoded(), to: group.room)
            } else { try await finish(handle) }
            for step in owedRoleSteps[group.room] ?? [] where step.hasPrefix(sent) { paid(step, in: group.room) }
        }
        let power = try await rooms.power(of: group.room)
        let here = Set(power.members.map { $0.username.lowercased() })
        for (handle, adding) in group.roles.adding.sorted(by: { $0.key < $1.key }) where !adding.isInvitation && !here.contains(handle) {
            try await finish(handle)
        }
        for request in group.roles.invited {
            let handle = request.username
            let started = group.roles.adding[handle]
            if here.contains(handle) {
                // Already here some other way, so the request has nothing to do.
                if let started { try await keepRole(started, handle) } else { try await finish(handle) }
                continue
            }
            if started == nil {
                let asker = power.members.first { $0.username.lowercased() == request.by && !$0.isInvited }.map(group.member)
                guard let asker, (asker.customRole?.people ?? .neither) != .neither else { try await finish(handle); continue }
                guard group.roles.removed[handle] == nil, power.members.count < GroupLimits.maxMembers else { continue }
            }
            // One the person's own settings refuse isn't tried at every refresh.
            if let tried = triedRoleInvites[group.room + handle], Date.now.timeIntervalSince(tried) < 3_600 { continue }
            let last = try await rooms.lastMembershipEvent(of: handle, in: group.room)
            if let started, started.before != last {
                // Said no, or removed since. What was opened for them closes again.
                var isOut = true
                for room in channels(of: group).map(\.room) + docs(of: group).map(\.room) {
                    if !(await takeOut(handle, from: room, in: group)) { isOut = false }
                }
                if isOut {
                    try await endEarlierRole(of: handle, in: group)
                    try await finish(handle)
                }
                continue
            }
            let held = power.rules.users.first { $0.key.lowercased() == handle }?.value ?? 0
            guard held < mine else { ownersOnly.append(handle); continue }
            if started == nil {
                try await rooms.post(GroupPost.memberAdded(handle, joinAs: request.joinAs, before: last).encoded(), to: group.room)
            }
            guard let now = await self.group(group, showing: { $0.adding[handle] != nil }), let adding = now.roles.adding[handle] else { continue }
            // Exactly the level they're to have, whatever the room remembered.
            try await rooms.change(RoomLevelChange(users: [handle: now.roles.level(joiningAs: adding.joinAs)]), in: group.room)
            do {
                try await rooms.inviteOnly(handle, to: group.room)
                recordInviteTimestamp(handle, in: group.room, at: .now)
                if case .role = adding.joinAs, let event = try? await rooms.lastMembershipEvent(of: handle, in: group.room) {
                    owe(Self.sentStep + handle + " " + event, in: group.room)
                }
                try await keepRole(adding, handle, sentNow: true)
            } catch {
                guard try await !rooms.freshMembers(of: group.room).contains(where: { $0.username.lowercased() == handle }) else { continue }
                triedRoleInvites[group.room + handle] = .now
                notice = "Couldn’t invite @\(handle): \(Self.describe(error))"
            }
        }
        return ownersOnly
    }

    // MARK: Steps that outlast a change

    // Some steps leave nothing in the room to compare with, so they're written down first and crossed off once
    // they've gone through, on this device, across launches.
    private static let rotateStep = "rotate ", tellStep = "tell ", sentStep = "sent ", groupStep = "group"

    private func owe(_ step: String, in group: String) {
        guard owedRoleSteps[group]?.contains(step) != true else { return }
        owedRoleSteps[group, default: []].append(step)
    }

    private func paid(_ step: String, in group: String) {
        let left = (owedRoleSteps[group] ?? []).filter { $0 != step }
        owedRoleSteps[group] = left.isEmpty ? nil : left
    }

    /// Takes someone out and locks what's posted next with a new key. If only the first happened, the second is
    /// still owed.
    private func takeOut(_ handle: String, from room: String, in group: Group) async -> Bool {
        guard let inside = try? await rooms.freshMembers(of: room) else { return false }
        guard inside.contains(where: { $0.username.lowercased() == handle }) else {
            guard owedRoleSteps[group.room]?.contains(Self.rotateStep + room) == true else { return true }
            guard (try? await rooms.rotateSession(in: room)) != nil else { return false }
            paid(Self.rotateStep + room, in: group.room)
            return true
        }
        owe(Self.rotateStep + room, in: group.room)
        guard await removeAndRotate(handle, from: room) else { return false }
        paid(Self.rotateStep + room, in: group.room)
        return true
    }

    /// The room is gone for good, so nothing is owed in it.
    func forgetSteps(in room: String, of group: String) {
        for step in [Self.rotateStep, Self.tellStep] { paid(step + room, in: group) }
    }

    private func finishSteps(in room: RoleRoom, group: Group) async throws {
        let owed = owedRoleSteps[group.room] ?? []
        if owed.contains(Self.rotateStep + room.id) {
            try await rooms.rotateSession(in: room.id)
            paid(Self.rotateStep + room.id, in: group.room)
        }
        guard owed.contains(Self.tellStep + room.id) else { return }
        // People who just came in can't read whose room it is, or anything written before.
        switch room {
        case .channel(let channel):
            try await rooms.post(GroupPost.binding(to: group.room, kind: channel.kind).encoded(), to: channel.room)
        case .doc(let doc):
            try await rooms.post(GroupPost.docBinding(to: group.room).encoded(), to: doc.room)
            let isSent = try await postDocSnapshotIfPossible(doc, in: group)
            if !isSent, try await !readDoc(doc, in: group).isClosed {
                throw SharedRoomError.failed("The people just added to a doc don’t have a copy of it yet.")
            }
        }
        paid(Self.tellStep + room.id, in: group.room)
    }

    private func apply(_ plan: GroupRolePlan, in room: RoleRoom, group: Group) async throws {
        // Levels and rules go in one event before any invitation, so nobody arrives with more than their role.
        var change = plan.change
        change.users.merge(plan.add) { _, new in new }
        if !change.isEmpty { try await rooms.change(change, in: room.id) }
        guard !plan.add.isEmpty else { return }
        owe(Self.tellStep + room.id, in: group.room)
        owe(Self.groupStep, in: group.room)
        for handle in plan.add.keys.sorted() { try await rooms.inviteOnly(handle, to: room.id) }
    }

    private static func occupants(_ power: GroupRoomPower) -> GroupRolePlan.Occupants {
        Dictionary(power.members.map { ($0.username.lowercased(), $0.level) }, uniquingKeysWith: { first, _ in first })
    }

    private static func unfinished(_ plan: GroupRolePlan, in room: RoleRoom) -> String {
        let place = switch room {
        case .channel(let channel): "#\(channel.name)"
        case .doc: "a doc"
        }
        func names(_ handles: some Sequence<String>) -> String { handles.sorted().map { "@\($0)" }.formatted(.list(type: .and)) }
        if !plan.remove.isEmpty { return "\(names(plan.remove)) can still read \(place)." }
        if !plan.add.isEmpty { return "\(names(plan.add.keys)) can’t open \(place) yet." }
        if !plan.change.users.isEmpty { return "\(names(plan.change.users.keys)) can still do what they could before in \(place)." }
        return "\(place) hasn’t changed."
    }

    // MARK: Saying what changes

    private func access(_ choice: GroupRoleChoice, toChannel room: String, in group: Group) -> RoleChannelAccess {
        switch choice {
        case .custom(let id): group.roles.role(id)?.access(toChannel: room) ?? .post
        case .base(.guest): .noAccess
        case .base: .post
        }
    }

    private func access(_ choice: GroupRoleChoice, toDoc room: String, in group: Group) -> GroupDocAccess {
        switch choice {
        case .custom(let id): group.roles.role(id)?.access(toDoc: room) ?? group.docDefault
        case .base(let role): GroupDocAccessSnapshot.inherited(role, docDefault: group.docDefault)
        }
    }

    /// Docs that follow the group. One with its own access list decides for itself, so it isn't a role's to open.
    func roleDocs(in group: Group) -> [(doc: GroupDoc, title: String)] {
        let rows: [GroupDocRowItem] = if case .ready(let rows)? = docsLoadState[group.room] { rows } else { [] }
        return docs(of: group).filter { !$0.restricted }.map { doc in
            (doc, rows.first { $0.doc.room == doc.room }?.docTitle ?? "Untitled")
        }
    }

    func difference(from old: GroupRoleChoice, to new: GroupRoleChoice, in group: Group) -> GroupRoleDifference {
        GroupRoleDifference(
            channels: group.channels.filter { $0.kind != .adminWiki }.map {
                (Self.label($0), access(old, toChannel: $0.room, in: group), access(new, toChannel: $0.room, in: group))
            },
            docs: roleDocs(in: group).map { ($0.title, access(old, toDoc: $0.doc.room, in: group), access(new, toDoc: $0.doc.room, in: group)) }
        )
    }

    func difference(from old: GroupCustomRole, to new: GroupCustomRole, in group: Group) -> GroupRoleDifference {
        GroupRoleDifference(
            channels: group.channels.filter { $0.kind != .adminWiki }.map {
                (Self.label($0), old.access(toChannel: $0.room), new.access(toChannel: $0.room))
            },
            docs: roleDocs(in: group).map { ($0.title, old.access(toDoc: $0.doc.room), new.access(toDoc: $0.doc.room)) }
        )
    }

    static func label(_ channel: GroupChannel) -> String {
        channel.kind == .text || channel.kind == .voice ? "#\(channel.name)" : channel.name.capitalized
    }

    static func choice(of member: GroupMember) -> GroupRoleChoice {
        member.customRole.map { .custom($0.id) } ?? .base(member.role)
    }
}
