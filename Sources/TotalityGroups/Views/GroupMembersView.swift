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

    private var current: Group { model.group(group.room) ?? group }
    private var ownRole: GroupRole? { model.ownRole(in: current) }

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    if let ownRole, ownRole.manages { inviteCard(ownRole) }
                    if let notice = model.notice {
                        StateBanner(notice, systemImage: "exclamationmark.circle")
                            .onTapGesture { model.notice = nil }
                    }
                    VStack(spacing: Space.s2) {
                        ForEach(current.members) { member in row(member) }
                    }
                    Text("Removing someone keeps what they wrote. They can't read anything sent after.")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .padding(.horizontal, Space.s1)
                }
                .padding(Space.s4)
            }
            .background(Backdrop().ignoresSafeArea())
            .navigationTitle("Members")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", action: onDone) } }
            .confirmationDialog(
                removing.map { "Remove @\($0.username)?" } ?? "",
                isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                titleVisibility: .visible
            ) {
                if let member = removing {
                    Button("Remove from \(current.name)", role: .destructive) {
                        Task { await model.remove(member, from: current) }
                    }
                }
            } message: {
                Text("They leave every channel. What they wrote stays.")
            }
            .sheet(item: $guest) { member in
                GuestChannelsView(model: model, group: current, member: member) { guest = nil }
            }
        }
    }

    private func inviteCard(_ own: GroupRole) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s3) {
            Text("Invite by username")
                .font(Typeface.headline)
                .foregroundStyle(theme.textPrimary.color)
            HStack(spacing: Space.s2) {
                TextField("", text: $handle, prompt: placeholder("@username"))
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                    .raisedField()
                Menu {
                    Picker("Role", selection: $role) {
                        ForEach(own.grantable) { Text($0.name).tag($0) }
                    }
                } label: {
                    Text(role.name)
                        .font(Typeface.callout)
                        .foregroundStyle(theme.textPrimary.color)
                }
            }
            HeaderPill("Invite", isProminent: true) {
                let typed = handle
                Task { if await model.invite(typed, as: role, to: current) { handle = "" } }
            }
            .disabled(model.isWorking || GroupsModel.handle(handle).isEmpty)
        }
        .itemCard()
    }

    private func row(_ member: GroupMember) -> some View {
        let theme = Theme.current
        let stillIn = model.unfinishedRemovals[current.room]?[member.username.lowercased()]
        return HStack(spacing: Space.s3) {
            PersonFace(photo: nil, name: member.username, diameter: Metric.headerButton)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text("@\(member.username)")
                    .font(Typeface.body)
                    .foregroundStyle(theme.textPrimary.color)
                Text(detail(member, stillIn: stillIn))
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            Spacer(minLength: Space.s2)
            if let own = ownRole, own.canChange(member.role, to: .guest) || (own.manages && member.isInvited && member.role < own) {
                Menu {
                    if !member.isInvited {
                        Picker("Role", selection: Binding(get: { member.role }, set: { new in
                            Task { await model.setRole(new, for: member, in: current) }
                        })) {
                            ForEach(own.grantable) { Text($0.name).tag($0) }
                        }
                    }
                    if own.manages, member.role == .guest, !member.isInvited {
                        Button("Allowed channels", systemImage: "number") { guest = member }
                    }
                    Button(stillIn == nil ? "Remove" : "Try removing again", systemImage: "person.badge.minus", role: .destructive) {
                        removing = member
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(width: Metric.headerButton, height: Metric.headerButton)
                        .foregroundStyle(theme.textSecondary.color)
                }
                .accessibilityLabel("Change @\(member.username)")
                .disabled(model.isWorking)
            }
        }
        .itemCard()
    }

    private func detail(_ member: GroupMember, stillIn: [String]?) -> String {
        var parts = [member.role.name]
        if member.isInvited { parts.append("Invited") }
        if member.username.lowercased() == model.ownUsername?.lowercased() { parts.append("You") }
        if let stillIn { parts.append("Still in " + stillIn.map { "#\($0)" }.joined(separator: ", ")) }
        if let missed = model.unfinishedRoles[current.room]?[member.username.lowercased()] {
            parts.append("Role not changed in " + missed.map { "#\($0)" }.joined(separator: ", "))
        }
        return parts.joined(separator: " · ")
    }
}
