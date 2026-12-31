import SwiftUI
import TotalityCore
import TotalityUI

/// Everyone in a group, with their role (mockup screen 10). Admins and the owner invite by @username and
/// change roles below their own. Invite links come later, with their own review.
struct GroupMembersView: View {
    let model: GroupsModel
    let group: Group
    @State private var removing: GroupMember?
    @State private var guest: GroupMember?
    /// Whose role or removal is going through. It goes room by room, so it can take a few seconds.
    @State private var changing: String?
    @State private var inviting = false
    @Environment(\.peopleFaces) private var faces
    @Environment(\.personCard) private var card
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var viewing: GroupMember?
    @State private var picking: GroupMember?
    @State private var giving: Giving?
    @State private var showingRoles = false

    /// A role about to be given, when it's worth saying first what it takes away or opens.
    private struct Giving {
        let member: GroupMember
        let choice: GroupRoleChoice
        let name: String
        let consequence: String
    }

    private var current: Group { model.group(group.room) ?? group }
    private var ownRole: GroupRole? { model.group(group.room).flatMap { model.ownRole(in: $0) } }
    private var canInvite: Bool {
        guard let live = model.group(group.room), !model.stale.contains(live.room), !model.closed else { return false }
        return model.canInvite(to: live)
    }

    var body: some View {
        let theme = Theme.current
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Space.s4) {
                if let notice = model.notice {
                    StateBanner(notice, systemImage: "exclamationmark.circle")
                        .onTapGesture { model.notice = nil }
                }
                LazyVStack(spacing: Space.s3) {
                    let members = joined
                    ForEach(members) { member in
                        if member.id != members.first?.id { RowLine() }
                        row(member)
                    }
                }
                .itemCard()
                let waiting = current.members.filter(\.isInvited)
                if !waiting.isEmpty || !asked.isEmpty || !leaving.isEmpty {
                    SectionLabel("Invited")
                    ForEach(waiting) { member in invitedRow(member) }
                    ForEach(asked, id: \.username) { invite in askedRow(invite) }
                    ForEach(leaving, id: \.self) { handle in leavingRow(handle) }
                }
            }
            .padding(Space.s4)
        }
        .background(Backdrop().ignoresSafeArea())
        .clippedAboveBar()
        .clearsBottomBar()
        .pushedHeader("People") {
            if canInvite {
                HeaderButton("Invite", systemImage: "plus") { inviting = true }
            } else {
                Text("Ask an admin first").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            }
        }
        .sheet(isPresented: $inviting) { GroupInviteSheet(model: model, group: current) { inviting = false } }
        .sheet(item: $picking) { member in
            if let ownRole {
                RolePickSheet(choices: choices(ownRole), current: GroupsModel.choice(of: member), roles: current.roles) { new in
                    picking = nil
                    if new != GroupsModel.choice(of: member) {
                        give(new, named: choices(ownRole).first { $0.choice == new }?.name ?? "", to: member)
                    }
                } onClose: { picking = nil }
                .halfSheet()
            }
        }
        .sheet(item: $viewing) { member in
            if let card { card(member.username) { viewing = nil } }
        }
        // What was said here is about this page, so it doesn't follow to the next one.
        .onDisappear { model.notice = nil }
        .confirmationDialog(
            removing.map { "Remove \(shown($0.username))?" } ?? "",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible
        ) {
            if let member = removing {
                Button("Remove from \(current.name)", role: .destructive) {
                    change(member) {
                        ownRole?.manages == true ? await model.remove(member, from: current) : await model.removeWithRole(member, from: current)
                    }
                }
            }
        } message: {
            Text("They leave every channel. What they wrote stays. They can’t read anything sent after."
                 + (removing.map { model.endsLinks(losing: $0, in: current) } == true ? Self.linksEnd : ""))
        }
        .confirmationDialog(
            giving.map { "Give \(shown($0.member.username)) the \($0.name) role?" } ?? "",
            isPresented: Binding(get: { giving != nil }, set: { if !$0 { giving = nil } }),
            titleVisibility: .visible
        ) {
            if let giving {
                Button(giving.consequence == Self.linksEnd ? "Change role" : "Give role") {
                    change(giving.member) { await model.give(giving.choice, to: giving.member, in: current) }
                }
                Button("Cancel", role: .cancel) {}
            }
        } message: {
            Text(giving?.consequence.trimmingCharacters(in: .whitespaces) ?? "")
        }
        .navigationDestination(isPresented: $showingRoles) { GroupRolesView(model: model, group: current) }
        .sheet(item: $guest) { member in
            GuestChannelsView(model: model, group: current, member: member) { guest = nil }
        }
    }

    private var joined: [GroupMember] { current.members.filter { !$0.isInvited } }

    private func shown(_ username: String) -> String { personName(username, faces) }

    private func invitedRow(_ member: GroupMember) -> some View {
        let theme = Theme.current
        let canUndo = (ownRole.map { $0.manages && member.role < $0 } ?? false) || model.canRemove(member, from: current)
        return HStack(spacing: Space.s3) {
            MemberFace(member.username)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(shown(member.username)).font(Typeface.body).foregroundStyle(theme.textPrimary.color)
                Text(model.lapses(member.username, in: current.room) ?? detail(member, stillIn: nil))
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: Space.s2)
            if changing == member.id {
                ProgressView()
            } else if canUndo {
                HeaderPill("Undo") {
                    change(member) {
                        ownRole?.manages == true ? await model.remove(member, from: current) : await model.removeWithRole(member, from: current)
                    }
                }
                .accessibilityLabel("Undo the invitation to \(shown(member.username))")
                .disabled(model.isWorking)
            }
        }
        .itemCard()
    }

    /// People a custom role asked for whom no admin's phone has invited yet.
    private var asked: [GroupRoleInvite] {
        let here = Set(current.members.map { $0.username.lowercased() })
        return current.roles.invited.filter { !here.contains($0.username) }
    }

    private func askedRow(_ invite: GroupRoleInvite) -> some View {
        HStack(spacing: Space.s3) {
            MemberFace(invite.username)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(shown(invite.username)).font(Typeface.body).foregroundStyle(Theme.current.textPrimary.color)
                Text("Waiting for an admin").font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if ownRole?.manages == true {
                Button { Task { await model.dismissInvite(invite, in: current) } } label: {
                    Image(systemName: "xmark").font(Typeface.body).fixedIcon()
                        .frame(width: Metric.headerButton, height: Metric.headerButton)
                }
                .buttonStyle(TextPress())
                .foregroundStyle(Theme.current.textSecondary.color)
                .accessibilityLabel("Don’t invite \(shown(invite.username))")
                .disabled(model.isWorking)
            }
        }
        .itemCard()
    }

    /// Removed by someone whose role can't take people out of docs.
    private var leaving: [String] {
        let here = Set(current.members.map { $0.username.lowercased() })
        return current.roles.removed.keys.filter { !here.contains($0) }.sorted()
    }

    /// "@mckay’s or @dana’s", whose phones can finish what a custom role started.
    private var managers: String {
        current.members.filter { $0.role.manages && !$0.isInvited }.prefix(3).map { "\(shown($0.username))’s" }.formatted(.list(type: .or))
    }

    private func leavingRow(_ handle: String) -> some View {
        HStack(spacing: Space.s3) {
            MemberFace(handle)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(shown(handle)).font(Typeface.body).foregroundStyle(Theme.current.textPrimary.color)
                Text("Removed from chat · May still open docs until \(managers) phone is online")
                    .font(Typeface.caption)
                    .foregroundStyle(Theme.current.textSecondary.color)
            }
            Spacer(minLength: 0)
        }
        .itemCard()
        .accessibilityElement(children: .combine)
    }

    /// The built-in roles this person can give, and the group's own.
    private func choices(_ own: GroupRole) -> [(choice: GroupRoleChoice, name: String)] {
        own.grantable.reversed().map { (choice: GroupRoleChoice.base($0), name: $0.name) }
            + current.roles.list.map { (choice: GroupRoleChoice.custom($0.id), name: $0.name) }
    }

    private func give(_ choice: GroupRoleChoice, named name: String, to member: GroupMember) {
        let now = GroupsModel.choice(of: member)
        guard choice != now else { return }
        let difference = model.difference(from: now, to: choice, in: current)
        let links = choice != .base(.admin) && model.endsLinks(losing: member, in: current) ? Self.linksEnd : ""
        guard case .base = now, case .base = choice else {
            if !difference.isEmpty {
                giving = Giving(member: member, choice: choice, name: name,
                                consequence: difference.sentence(for: shown(member.username)) + links)
                return
            }
            return change(member) { await model.give(choice, to: member, in: current) }
        }
        guard links.isEmpty else {
            giving = Giving(member: member, choice: choice, name: name, consequence: links)
            return
        }
        change(member) { await model.give(choice, to: member, in: current) }
    }

    private static let linksEnd = " Invite links they could copy stop working."

    /// One person: their face, name and role. A tap offers what can be done with them.
    private func row(_ member: GroupMember) -> some View {
        let theme = Theme.current
        let stillIn = model.unfinishedRemovals[current.room]?[member.username.lowercased()]
        let note = note(member, stillIn: stillIn)
        return Menu {
            if card != nil { Button("View profile", systemImage: "person.crop.circle") { viewing = member } }
            if let own = ownRole, own.canChange(member.role, to: .guest) {
                Button("Role…", systemImage: "person.crop.circle.badge.checkmark") { picking = member }
                Button("Edit roles…", systemImage: "person.2") { showingRoles = true }
                if own.manages, member.role == .guest {
                    Button("Allowed channels", systemImage: "number") { guest = member }
                }
            }
            if ownRole.map({ $0.canChange(member.role, to: .guest) }) == true || model.canRemove(member, from: current) {
                Button(stillIn == nil ? "Remove" : "Try removing again", systemImage: "person.badge.minus", role: .destructive) {
                    removing = member
                }
            }
        } label: {
            HStack(spacing: Space.s3) {
                MemberFace(member.username, opens: false)
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(shown(member.username)).font(Typeface.body).foregroundStyle(theme.textPrimary.color)
                    if let note {
                        Text(note).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                    }
                    // Large text leaves no room beside the name, so the role goes under it.
                    if typeSize.isAccessibilitySize {
                        Text(model.isComingByLink(member, in: current) ? GroupRole.member.name : member.roleName)
                            .font(Typeface.callout).foregroundStyle(theme.textSecondary.color)
                    }
                }
                Spacer(minLength: Space.s2)
                if changing == member.id {
                    ProgressView()
                } else {
                    if !typeSize.isAccessibilitySize {
                        Text(model.isComingByLink(member, in: current) ? GroupRole.member.name : member.roleName)
                            .font(Typeface.callout).foregroundStyle(theme.textSecondary.color)
                    }
                }
            }
            .multilineTextAlignment(.leading)
            .contentShape(Rectangle())
        }
        .disabled(model.isWorking || changing != nil)
        .accessibilityElement(children: .combine)
    }

    /// What's unfinished or particular about someone, under their name.
    private func note(_ member: GroupMember, stillIn: [String]?) -> String? {
        let parts = detail(member, stillIn: stillIn).components(separatedBy: " · ")
        // The role is on the right of the row already.
        let rest = parts.first == member.roleName || parts.first == GroupRole.member.name ? Array(parts.dropFirst()) : parts
        return rest.isEmpty ? nil : rest.joined(separator: " · ")
    }

    private func change(_ member: GroupMember, _ work: @escaping () async -> Bool) {
        guard changing == nil else { return }
        changing = member.id
        Task { _ = await work(); changing = nil }
    }

    private func detail(_ member: GroupMember, stillIn: [String]?) -> String {
        if current.roles.invited.contains(where: { $0.username == member.username.lowercased() }) {
            return (member.isInvited ? "Invited" : "Joined") + " · Channels open once \(managers) phone is online"
        }
        // The invitation a link sends gives nothing yet, but Member is what they'll be.
        var parts = [model.isComingByLink(member, in: current) ? GroupRole.member.name : member.roleName]
        if member.isInvited { parts.append("Invited") }
        if member.username.lowercased() == model.ownUsername?.lowercased() {
            #if DEBUG
            if !(faces is TrailFaces) { parts.append("You") }
            #else
            parts.append("You")
            #endif
        }
        if current.roles.isLeaving(member.username.lowercased()) {
            parts.append(current.roles.removed[member.username.lowercased()] == nil ? "Becoming a Guest" : "Being removed")
        }
        if let stillIn { parts.append("Still in " + stillIn.map { "#\($0)" }.joined(separator: ", ")) }
        if let missed = model.unfinishedRoles[current.room]?[member.username.lowercased()] {
            parts.append("Role not changed in " + missed.map { "#\($0)" }.joined(separator: ", "))
        }
        return parts.joined(separator: " · ")
    }
}

struct InvitationDraft {
    var typed = ""
    var picked: [String] = []

    mutating func finish(_ username: String, sent: Bool) {
        guard sent else { return }
        picked.removeAll { $0 == username }
        if GroupsModel.handle(typed) == username.lowercased() { typed = "" }
    }
}

/// Inviting people: pick or type a username, or hand out a link.
struct GroupInviteSheet: View {
    let model: GroupsModel
    let group: Group
    let onDone: () -> Void
    @State private var draft = InvitationDraft()
    @State private var role: GroupRole = .member
    @State private var sending = false
    @State private var makingLink = false
    @State private var copied: String?
    @Environment(\.peopleFaces) private var faces

    private var current: Group { model.group(group.room) ?? group }
    private var ownRole: GroupRole? { model.group(group.room).flatMap { model.ownRole(in: $0) } }
    private var canInvite: Bool {
        guard let live = model.group(group.room), !model.stale.contains(live.room), !model.closed else { return false }
        return model.canInvite(to: live)
    }
    private var manages: Bool { ownRole?.manages == true }

    private var people: [String] {
        let query = GroupsModel.handle(draft.typed).lowercased()
        guard canInvite else { return [] }
        let known = model.inviteCandidates(for: current)
        guard !query.isEmpty else { return known }
        let found = known.filter { $0.lowercased().contains(query) || (faces?.shownName(of: $0).lowercased().contains(query) ?? false) }
        return found.contains { $0.lowercased() == query } ? found : found + [query]
    }

    var fixedJoin: String? {
        guard !manages, canInvite, let custom = model.customRole(in: current) else { return nil }
        switch custom.joinAs {
        case .guest: return GroupRole.guest.name
        case .role(let id):
            guard let role = current.roles.role(id), role.people == .neither else { return GroupRole.guest.name }
            return role.name
        case .member: return GroupRole.member.name
        }
    }

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    HStack(spacing: Space.s2) {
                        Image(systemName: "magnifyingglass").foregroundStyle(theme.textSecondary.color).accessibilityHidden(true)
                        TextField("", text: $draft.typed, prompt: placeholder("Username"))
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                            .autocorrectionDisabled()
                            .accessibilityLabel("Username")
                    }
                    .raisedField()
                    if let notice = model.notice {
                        StateBanner(notice, systemImage: "exclamationmark.circle").onTapGesture { model.notice = nil }
                    }
                    let matches = people
                    let shownPeople = matches + draft.picked.filter { !matches.contains($0) }
                    if !shownPeople.isEmpty {
                        LazyVStack(spacing: Space.s3) {
                            ForEach(shownPeople, id: \.self) { username in
                                if username != shownPeople.first { RowLine() }
                                personRow(username)
                            }
                        }
                        .itemCard()
                    }
                    if let fixedJoin {
                        HStack(spacing: Space.s2) {
                            Text("Joins as").font(Typeface.tileRow).foregroundStyle(theme.textPrimary.color)
                            Spacer(minLength: 0)
                            Text(fixedJoin).font(Typeface.callout).foregroundStyle(theme.textSecondary.color)
                        }
                        .itemCard()
                    }
                    if manages { links }
                }
                .padding(Space.s4)
            }
            .disabled(sending)
            .background(Backdrop().ignoresSafeArea())
            .safeAreaInset(edge: .bottom) {
                if !canInvite {
                    Text("Ask an admin first").font(Typeface.body).foregroundStyle(theme.textSecondary.color).padding(Space.s4)
                } else {
                    HeaderPill(sending ? "Inviting…" : role == .member ? "Send invites" : "Invite as \(role.name)", isProminent: true, expands: true) { send() }
                        .disabled(model.isWorking || sending || draft.picked.isEmpty)
                        .padding(Space.s4)
                }
            }
            .sheetHeader("Invite", close: "Cancel", isCloseDisabled: sending, onClose: onDone) {
                if manages, let own = ownRole {
                    HeaderMenu("Joins as", systemImage: "ellipsis") {
                        Picker("Joins as", selection: $role) {
                            ForEach(own.grantable) { Text($0.name).tag($0) }
                        }
                    }
                    .disabled(sending)
                }
            }
            .onChange(of: ownRole) { role = .member }
            .task(id: manages) {
                guard manages, model.inviteKeychain != nil else { return }
                model.loadInviteLinks(for: current)
                await model.refreshInviteLinks(for: current)
            }
            .sheet(isPresented: $makingLink) {
                NewInviteLinkSheet(model: model, group: current) { makingLink = false }.halfSheet()
            }
            .onDisappear { model.notice = nil }
        }
        .groupSheet(.invite, expanded: draft.picked.count > 2 || people.count > 2 || (model.activeInviteLinks[current.room]?.count ?? 0) > 1 || model.notice != nil)
        .interactiveDismissDisabled(sending)
    }

    private func personRow(_ username: String) -> some View {
        let isOn = draft.picked.contains(username)
        return Button {
            if isOn { draft.picked.removeAll { $0 == username } } else { draft.picked.append(username) }
        } label: {
            HStack(spacing: Space.s3) {
                MemberFace(username, opens: false)
                Text(personName(username, faces))
                    .font(Typeface.body).foregroundStyle(Theme.current.textPrimary.color)
                Spacer(minLength: 0)
                TickMark(isDone: isOn)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    @ViewBuilder private var links: some View {
        HStack {
            SectionLabel("Links")
            Spacer(minLength: 0)
            Button("New link") { makingLink = true }
                .font(Typeface.callout.weight(.semibold))
                .foregroundStyle(Theme.current.textPrimary.color)
                .buttonStyle(TextPress())
                .touchTarget()
        }
        ForEach(model.activeInviteLinks[current.room] ?? []) { link in
            HStack(spacing: Space.s3) {
                NavigationLink {
                    GroupInviteLinksView(model: model, group: current)
                } label: {
                    HStack(spacing: Space.s3) {
                        TileIconSquare("link", color: Theme.current.blue.color)
                        VStack(alignment: .leading, spacing: Space.s1) {
                            Text("Joins as Member").font(Typeface.tileRow.weight(.medium)).foregroundStyle(Theme.current.textPrimary.color)
                            Text(GroupInviteLinksView.use(of: link)).font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(SoftPress())
                if model.originalInviteURL(for: link.id) != nil {
                    HeaderPill(copied == link.id ? "Copied" : "Copy") {
                        Task {
                            guard let value = await model.copyableURL(for: link) else {
                                copied = nil
                                model.notice = "This link can’t be copied."
                                return
                            }
                            copied = Clipboard.copy(value) ? link.id : nil
                        }
                    }
                }
            }
            .itemCard()
        }
    }

    private func send() {
        guard !sending, !draft.picked.isEmpty, canInvite else { return }
        sending = true
        Task {
            for username in draft.picked {
                guard canInvite else { break }
                let sent = manages ? await model.invite(username, as: role, to: current)
                    : await model.inviteWithRole(username, to: current)
                draft.finish(username, sent: sent)
                guard sent else { break }
            }
            sending = false
            if draft.picked.isEmpty { onDone() }
        }
    }
}

/// The roles someone can be given, with the one they have ticked.
struct RolePickSheet: View {
    let choices: [(choice: GroupRoleChoice, name: String)]
    let current: GroupRoleChoice
    let roles: GroupRoles
    let onPick: (GroupRoleChoice) -> Void
    let onClose: () -> Void

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(spacing: Space.s3) {
                    ForEach(choices, id: \.choice) { item in
                        if item.choice != choices.first?.choice { RowLine() }
                        Button { onPick(item.choice) } label: {
                            HStack(spacing: Space.s3) {
                                VStack(alignment: .leading, spacing: Space.s1) {
                                    Text(item.name).font(Typeface.tileRow.weight(.medium)).foregroundStyle(theme.textPrimary.color)
                                    if let detail = roles.list.first(where: { $0.name == item.name })?.summary {
                                        Text(detail).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                                    }
                                }
                                .multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                                TickMark(isDone: item.choice == current)
                            }
                            .frame(minHeight: Metric.headerButton)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(SoftPress())
                        .accessibilityAddTraits(item.choice == current ? .isSelected : [])
                    }
                }
                .itemCard()
                .padding(Space.s4)
            }
            .background(Backdrop().ignoresSafeArea())
            .sheetHeader("Role", close: "Cancel", onClose: onClose)
        }
    }
}
