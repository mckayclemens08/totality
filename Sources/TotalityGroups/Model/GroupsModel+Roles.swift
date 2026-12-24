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
        group.members.first { $0.username.lowercased() == ownUsername?.lowercased() && !$0.isInvited }?.customRole
    }

    /// The owner and admins who haven't opened a Totality that understands custom roles. Until there are none,
    /// nobody can make or change a role: an older admin app would undo levels it doesn't know.
    public func rolesWait(for group: Group) -> [GroupMember] {
        group.members.filter { $0.role.manages && !group.roles.supports.contains($0.username.lowercased()) }
    }

    public func canEditRoles(in group: Group) -> Bool {
        ownRole(in: group)?.manages == true && !group.roles.isIncomplete && !group.listingIncomplete && rolesWait(for: group).isEmpty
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

    public func canRenameChannels(in group: Group) -> Bool {
        ownRole(in: group)?.manages == true || customRole(in: group)?.addsChannels == true
    }

    /// Whether this person's role lets them open a channel. Its name shows either way.
    public func opens(_ channel: GroupChannel, in group: Group) -> Bool {
        customRole(in: group)?.access(toChannel: channel.room) != .noAccess
    }

    /// Whether this person may add to a channel, forum, calendar or wiki. The server refuses them if not.
    public func canPost(in channel: GroupChannel, of group: Group) -> Bool {
        customRole(in: group).map { $0.access(toChannel: channel.room) == .post } ?? true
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
    private func group(_ shown: Group, showing isThere: (GroupRoles) -> Bool) async -> Group? {
        for attempt in 1...4 {
            guard let now = await current(shown), !closed else { return nil }
            if isThere(now.roles) { return now }
            if attempt < 4 { try? await Task.sleep(for: renameRecheck * attempt) }
        }
        return nil
    }

    @discardableResult
    public func saveRole(_ role: GroupCustomRole, in shown: Group) async -> Bool {
        guard !isWorking, let group = await rolesGroup(shown), !isWorking else { return false }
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
        isWorking = true
        defer { isWorking = false }
        do {
            // A role that can invite is never what someone invited by a role gets, or they could pass it on.
            if role.people != .neither {
                for var other in group.roles.list where other.joinAs == .role(role.id) {
                    other.joinAs = .member
                    try await rooms.post(GroupPost.role(other).encoded(), to: group.room)
                }
            }
            try await rooms.post(GroupPost.role(role).encoded(), to: group.room)
        } catch {
            notice = Self.describe(error)
            return false
        }
        guard let saved = await self.group(group, showing: { $0.role(role.id) == role }) else {
            if notice == nil { notice = "Couldn’t confirm the change to \(role.name). Try again." }
            return false
        }
        // For anyone who joined after the roles were made. Without it they'd only miss the names.
        try? await rooms.post(GroupPost.snapshot(of: saved).encoded(), to: group.room)
        return await settle(saved, title: "Changing \(role.name)")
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
            for (handle, id) in group.roles.assigned where id == role.id && !group.members.contains(where: { $0.username.lowercased() == handle }) {
                try await rooms.post(GroupPost.roleAssigned(nil, to: handle).encoded(), to: group.room)
            }
            for var other in group.roles.list where other.joinAs == .role(role.id) {
                other.joinAs = .member
                try await rooms.post(GroupPost.role(other).encoded(), to: group.room)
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

    /// Invites someone to the group's room. An admin's phone then gives them their role and their channels.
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
        guard group.members.count < GroupLimits.maxMembers else {
            notice = "This group is full (\(GroupLimits.maxMembers) people)."
            return false
        }
        isWorking = true
        defer { isWorking = false }
        do {
            // Posted first, so an admin's phone knows what to do with them whenever the invitation lands.
            try await rooms.post(GroupPost.memberInvited(handle).encoded(), to: group.room)
            try await rooms.inviteOnly(handle, to: group.room)
        } catch {
            notice = Self.describe(error)
            return false
        }
        await load()
        return true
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
        guard ownRole(in: group)?.manages == true || customRole(in: group)?.addsChannels == true else {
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
        _ = await settle(group, title: roleWork[group.room]?.title ?? "Finishing role changes")
    }

    /// Runs after each load in the app: says this phone understands roles, and on the owner's and admins' phones finishes
    /// whatever is left. Does nothing to a group that never had a custom role.
    public func settleRoles() async {
        guard !closed, phase == .ready, !settlingRoles else { return }
        settlingRoles = true
        defer { settlingRoles = false }
        let announced = announcedRoles.count
        for shown in groups where !stale.contains(shown.room) {
            guard !closed, !isWorking, let own = ownUsername?.lowercased(), let role = ownRole(in: shown) else { continue }
            if !shown.roles.supports.contains(own), !announcedRoles.contains(shown.room) {
                if (try? await rooms.post(GroupPost.supports([GroupRoles.feature]).encoded(), to: shown.room)) != nil {
                    announcedRoles.insert(shown.room)
                }
            }
            guard role.manages, !shown.listingIncomplete, !shown.roles.isIncomplete else { continue }
            // An admin who joined later can't read who announced support before they came.
            if role == .owner, !shown.roles.hasSnapshot, !announcedRoles.contains("all " + shown.room),
               shown.members.contains(where: { $0.role == .admin && shown.roles.supports.contains($0.username.lowercased()) }),
               (try? await rooms.post(GroupPost.snapshot(of: shown).encoded(), to: shown.room)) != nil {
                announcedRoles.insert("all " + shown.room)
            }
            guard shown.roles.everExisted || !shown.roles.requests.isEmpty else { continue }
            if role == .owner {
                for request in shown.roles.requests { await make(request, in: shown) }
            }
            // While something waits for the owner's phone, only the rooms can say whether it's been done.
            guard !isWorking, let group = group(shown.room),
                  roleWork[group.room] != nil || settledRoles[group.room] != Self.state(of: group) else { continue }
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
        hasher.combine(group.roles.list)
        hasher.combine(group.roles.assigned)
        hasher.combine(group.roles.invited)
        hasher.combine(group.roles.removed)
        hasher.combine(group.members)
        hasher.combine(group.channels.map(\.room))
        hasher.combine(group.docs)
        hasher.combine(group.docDefault)
        return hasher.finalize()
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

    /// Compares every room with the group's roles and changes what differs. Returns true when everything this
    /// phone may change is done, even if docs still wait for the owner's phone.
    /// `isQuiet` leaves out how far it's got, for the check after each load.
    func settle(_ shown: Group, title: String, isQuiet: Bool = false) async -> Bool {
        guard !closed, let own = ownRole(in: shown), own.manages, !shown.listingIncomplete, !shown.roles.isIncomplete else { return false }
        let mine = own.rawValue
        var group = shown
        let list: [RoleRoom] = channels(of: group).filter { $0.kind != .adminWiki }.map(RoleRoom.channel) + docs(of: group).map(RoleRoom.doc)
        let total = list.count
        var failures: [String] = []
        var waitingDocs = 0, waitingPeople: Set<String> = [], needsOwner = false
        var addedAnyone = false
        if !isQuiet { roleWork[group.room] = GroupRoleWork(title: title, phase: .changing(done: 0, total: total)) }

        // The group's own room first: it says who is a Member, and what everyone else is compared with.
        do {
            for invite in group.roles.invited {
                if case .role(let id) = invite.joinAs, group.roles.role(id) != nil, group.roles.assigned[invite.username] == nil,
                   group.members.contains(where: { $0.username.lowercased() == invite.username }) {
                    try await rooms.post(GroupPost.roleAssigned(id, to: invite.username).encoded(), to: group.room)
                }
            }
            guard let fresh = readGroup(try await rooms.history(of: group.room), room: group.room) else { throw SharedRoomError.notAllowed }
            group = fresh
            var power = try await rooms.power(of: group.room)
            let plan = GroupRolePlan.groupRoom(power.members.map(group.member), levels: Self.occupants(power), rules: power.rules, roles: group.roles, mine: mine)
            if !plan.change.isEmpty {
                try await rooms.change(plan.change, in: group.room)
                power = try await rooms.power(of: group.room)
            }
            needsOwner = plan.needsOwner
            let left = GroupRolePlan.groupRoom(power.members.map(group.member), levels: Self.occupants(power), rules: power.rules, roles: group.roles, mine: mine)
            guard left.change.isEmpty else { throw SharedRoomError.failed("The server didn’t take the change.") }
            // Taken from the room itself: what just changed may not have reached this phone's history yet.
            group.members = power.members.map(group.member)
        } catch {
            roleWork[group.room] = GroupRoleWork(title: title, phase: .failed(Self.describe(error)))
            return false
        }

        for (index, room) in list.enumerated() {
            guard !closed else { return false }
            do {
                var grants: GroupDocGrants?
                if case .doc(let doc) = room, doc.restricted { grants = try await readDoc(doc, in: group).grants }
                func plan(_ power: GroupRoomPower) -> GroupRolePlan {
                    switch room {
                    case .channel(let channel):
                        .channel(channel.room, roster: group.members, occupants: Self.occupants(power), rules: power.rules, roles: group.roles, mine: mine)
                    case .doc(let doc):
                        .doc(doc, roster: group.members, occupants: Self.occupants(power), grants: grants, docDefault: group.docDefault, roles: group.roles, mine: mine)
                    }
                }
                let todo = plan(try await rooms.power(of: room.id))
                if !todo.isEmpty {
                    // Taking away comes first, so stopping half way never leaves someone with more than before.
                    for handle in todo.remove { _ = await removeAndRotate(handle, from: room.id) }
                    if case .channel = room {
                        try await apply(todo, in: room, group: group, addedAnyone: &addedAnyone)
                    } else if own == .owner {
                        try await apply(todo, in: room, group: group, addedAnyone: &addedAnyone)
                    }
                    let left = plan(try await rooms.power(of: room.id))
                    if !left.isEmpty {
                        if case .doc = room, own != .owner, left.remove.isEmpty {
                            waitingDocs += 1
                            waitingPeople.formUnion(left.people)
                        } else {
                            failures.append(Self.unfinished(left, in: room))
                        }
                    }
                }
            } catch {
                failures.append(Self.describe(error))
            }
            if !isQuiet { roleWork[group.room] = GroupRoleWork(title: title, phase: .changing(done: index + 1, total: total)) }
        }

        // People someone with a custom role removed: out of what's no longer listed too, then marked done.
        for handle in group.roles.removed.keys.sorted() where !group.members.contains(where: { $0.username.lowercased() == handle }) {
            var isOut = unchecked(in: group).isEmpty && uncheckedRetired(in: group).isEmpty && uncheckedDocsForRemoval(in: group).isEmpty
            for room in retiredChannels(of: group).map(\.room) + retiredDocs(of: group).map(\.room) + channels(of: group).map(\.room) + docs(of: group).map(\.room) {
                if !(await removeAndRotate(handle, from: room)) { isOut = false }
            }
            if isOut { try? await rooms.post(GroupPost.memberRemoved(handle).encoded(), to: group.room) }
            else { failures.append("@\(handle) may still be in some channels or docs.") }
        }
        if addedAnyone || !group.roles.invited.isEmpty {
            do { try await repostDetails(of: group, includeAdmins: false) } catch { failures.append(Self.describe(error)) }
        }
        if failures.isEmpty, waitingDocs == 0 {
            for invite in group.roles.invited where group.members.contains(where: { $0.username.lowercased() == invite.username }) {
                try? await rooms.post(GroupPost.memberInvited(invite.username).encoded(), to: group.room)
            }
        }

        if let first = failures.first {
            settledRoles[group.room] = nil
            roleWork[group.room] = GroupRoleWork(title: title, phase: .failed(failures.count == 1 ? first : "\(first) And \(failures.count - 1) more."))
        } else if waitingDocs > 0 || needsOwner {
            let owner = group.owner ?? "the owner"
            let people = waitingPeople.sorted().map { "@\($0)" }.formatted(.list(type: .and))
            let detail = waitingDocs > 0
                ? "\(people) \(waitingPeople.count == 1 ? "keeps" : "keep") the old access to \(waitingDocs) \(waitingDocs == 1 ? "doc" : "docs") until @\(owner) opens Totality. Channels have changed."
                : "People with this role can’t invite until @\(owner) opens Totality."
            roleWork[group.room] = GroupRoleWork(title: "Waiting for @\(owner)’s phone", phase: .waiting(detail))
        } else {
            roleWork[group.room] = nil
        }
        await load()
        if failures.isEmpty, let now = self.group(group.room) { settledRoles[group.room] = Self.state(of: now) }
        return failures.isEmpty
    }

    private func apply(_ plan: GroupRolePlan, in room: RoleRoom, group: Group, addedAnyone: inout Bool) async throws {
        // Levels and rules go in one event before any invitation, so nobody arrives with more than their role.
        var change = plan.change
        change.users.merge(plan.add) { _, new in new }
        if !change.isEmpty { try await rooms.change(change, in: room.id) }
        guard !plan.add.isEmpty else { return }
        for handle in plan.add.keys.sorted() { try await rooms.inviteOnly(handle, to: room.id) }
        addedAnyone = true
        switch room {
        case .channel(let channel):
            try await rooms.post(GroupPost.binding(to: group.room, kind: channel.kind).encoded(), to: channel.room)
        case .doc(let doc):
            try await rooms.post(GroupPost.docBinding(to: group.room).encoded(), to: doc.room)
            try await postDocSnapshotIfPossible(doc, in: group)
        }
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
            (doc, rows.first { $0.doc.room == doc.room }?.preview.title ?? "Untitled")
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
