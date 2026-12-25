import SwiftUI
import TotalityCore
import TotalityUI

/// Everyone in a group, with their role (mockup screen 10). Admins and the owner invite by @username and
/// change roles below their own. Invite links come later, with their own review.
struct GroupMembersView: View {
    let model: GroupsModel
    let group: Group
    let onDone: () -> Void
    @State private var handle = ""
    @State private var role: GroupRole = .member
    @State private var removing: GroupMember?
    @State private var guest: GroupMember?
    /// Whose role or removal is going through. It goes room by room, so it can take a few seconds.
    @State private var changing: String?
    @State private var inviting = false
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
    private var ownRole: GroupRole? { model.ownRole(in: current) }

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    if let ownRole, ownRole.manages { inviteCard(ownRole) }
                    else if model.canInvite(to: current) { inviteCard(nil) }
                    if let notice = model.notice {
                        StateBanner(notice, systemImage: "exclamationmark.circle")
                            .onTapGesture { model.notice = nil }
                    }
                    VStack(spacing: Space.s2) {
                        ForEach(current.members) { member in row(member) }
                        ForEach(asked, id: \.username) { invite in askedRow(invite) }
                        ForEach(leaving, id: \.self) { handle in leavingRow(handle) }
                    }
                    if model.ownRole(in: current)?.manages == true || model.customRole(in: current)?.people == .inviteAndRemove {
                        Text("Removing someone keeps what they wrote. They can't read anything sent after.")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop().ignoresSafeArea())
            .sheetHeader("Members", close: "Done", onClose: onDone)
            // What was said here is about this page, so it doesn't follow to the next one.
            .onDisappear { model.notice = nil }
            .confirmationDialog(
                removing.map { "Remove @\($0.username)?" } ?? "",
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
                Text("They leave every channel. What they wrote stays.")
            }
            .confirmationDialog(
                giving.map { "Give @\($0.member.username) the \($0.name) role?" } ?? "",
                isPresented: Binding(get: { giving != nil }, set: { if !$0 { giving = nil } }),
                titleVisibility: .visible
            ) {
                if let giving {
                    Button("Give role") { change(giving.member) { await model.give(giving.choice, to: giving.member, in: current) } }
                    Button("Cancel", role: .cancel) {}
                }
            } message: {
                Text(giving?.consequence ?? "")
            }
            .navigationDestination(isPresented: $showingRoles) { GroupRolesView(model: model, group: current) }
            .sheet(item: $guest) { member in
                GuestChannelsView(model: model, group: current, member: member) { guest = nil }
            }
        }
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
                Text("@\(invite.username)").font(Typeface.body).foregroundStyle(Theme.current.textPrimary.color)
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
                .accessibilityLabel("Don’t invite @\(invite.username)")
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
        current.members.filter { $0.role.manages && !$0.isInvited }.prefix(3).map { "@\($0.username)’s" }.formatted(.list(type: .or))
    }

    private func leavingRow(_ handle: String) -> some View {
        HStack(spacing: Space.s3) {
            MemberFace(handle)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text("@\(handle)").font(Typeface.body).foregroundStyle(Theme.current.textPrimary.color)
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
        guard case .base = now, case .base = choice else {
            if !difference.isEmpty {
                giving = Giving(member: member, choice: choice, name: name, consequence: difference.sentence(for: "@\(member.username)"))
                return
            }
            return change(member) { await model.give(choice, to: member, in: current) }
        }
        change(member) { await model.give(choice, to: member, in: current) }
    }

    /// The role a person with a custom role invites people into. They can't choose it.
    private var fixedJoin: String {
        switch model.customRole(in: current)?.joinAs {
        case .guest: GroupRole.guest.name
        case .role(let id): current.roles.role(id)?.name ?? GroupRole.member.name
        case .member, nil: GroupRole.member.name
        }
    }

    private func inviteCard(_ own: GroupRole?) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s3) {
            SectionLabel("Invite by username")
            HStack(spacing: Space.s2) {
                TextField("", text: $handle, prompt: placeholder("@username"))
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                    .raisedField()
                if let own {
                    Menu {
                        Picker("Role", selection: $role) {
                            ForEach(own.grantable) { Text($0.name).tag($0) }
                        }
                    } label: {
                        HStack(spacing: Space.s1) {
                            Text(role.name).font(Typeface.callout).foregroundStyle(theme.textPrimary.color)
                            Image(systemName: "chevron.up.chevron.down").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                        }
                        .fixedSize()
                        .touchTarget()
                    }
                    .accessibilityLabel("Role, \(role.name)")
                } else {
                    Text(fixedJoin).font(Typeface.callout).foregroundStyle(theme.textPrimary.color).fixedSize()
                        .accessibilityLabel("Joins as \(fixedJoin)")
                }
            }
            HeaderPill(inviting ? "Inviting…" : "Invite", isProminent: true) {
                let typed = handle
                inviting = true
                Task {
                    let sent = own == nil ? await model.inviteWithRole(typed, to: current) : await model.invite(typed, as: role, to: current)
                    if sent { handle = "" }
                    inviting = false
                }
            }
            .disabled(model.isWorking || GroupsModel.handle(handle).isEmpty)
        }
        .itemCard()
    }

    private func row(_ member: GroupMember) -> some View {
        let theme = Theme.current
        let stillIn = model.unfinishedRemovals[current.room]?[member.username.lowercased()]
        return HStack(spacing: Space.s3) {
            MemberFace(member.username)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text("@\(member.username)")
                    .font(Typeface.body)
                    .foregroundStyle(theme.textPrimary.color)
                Text(detail(member, stillIn: stillIn))
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            Spacer(minLength: Space.s2)
            if changing == member.id {
                ProgressView().frame(width: Metric.headerButton, height: Metric.headerButton)
            } else if let own = ownRole, own.canChange(member.role, to: .guest) || (own.manages && member.isInvited && member.role < own) {
                Menu {
                    if !member.isInvited {
                        let choices = choices(own)
                        Picker("Role for @\(member.username)", selection: Binding(get: { GroupsModel.choice(of: member) }, set: { new in
                            give(new, named: choices.first { $0.choice == new }?.name ?? "", to: member)
                        })) {
                            ForEach(choices, id: \.choice) { Text($0.name).tag($0.choice) }
                        }
                        Button("Edit roles…", systemImage: "person.2") { showingRoles = true }
                    }
                    if own.manages, member.role == .guest, !member.isInvited {
                        Button("Allowed channels", systemImage: "number") { guest = member }
                    }
                    Button(stillIn == nil ? "Remove" : "Try removing again", systemImage: "person.badge.minus", role: .destructive) {
                        removing = member
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(Typeface.body).fixedIcon()
                        .frame(width: Metric.headerButton, height: Metric.headerButton)
                        .foregroundStyle(theme.textSecondary.color)
                }
                .accessibilityLabel("Change @\(member.username)")
                .disabled(model.isWorking)
            } else if model.canRemove(member, from: current) {
                Menu {
                    Button("Remove", systemImage: "person.badge.minus", role: .destructive) { removing = member }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(Typeface.body).fixedIcon()
                        .frame(width: Metric.headerButton, height: Metric.headerButton)
                        .foregroundStyle(theme.textSecondary.color)
                }
                .accessibilityLabel("Change @\(member.username)")
                .disabled(model.isWorking)
            }
        }
        .itemCard()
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
        if member.username.lowercased() == model.ownUsername?.lowercased() { parts.append("You") }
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
