import SwiftUI
import TotalityCore
import TotalityUI

/// A group or broadcast channel's info screen, opened by tapping its title: name and photo, who's in it,
/// who runs it, how it's protected, and the settings that are yours to change.
struct ChatInfoView: View {
    let chat: ChatModel
    let messages: MessagesModel
    /// You left, so the chat itself should close too.
    let onLeft: () -> Void
    let onDone: () -> Void

    @State private var members: [ChatMember] = []
    @State private var loaded = false
    @State private var photo: Data?
    @State private var editing = false
    @State private var showingSettings = false
    @State private var showingAllMembers = false
    @State private var adding = false
    @State private var confirmingLeave = false
    @State private var reporting = false
    @State private var reported = false
    @State private var removingMember: ChatMember?
    @State private var pendingSetting: Disappearing?
    @State private var problem: String?

    private var isChannel: Bool { chat.channelAccess != nil }
    private var ownID: String? { messages.userID }
    private var level: Int {
        if loaded, let own = ownID, members.contains(where: { $0.id == own }) { return ChatRoster.level(of: own, in: members) }
        return chat.channelAccess?.level ?? ChannelPower.follower
    }
    private var invitedPeople: [ChatMember] { members.filter(\.invited) }
    /// People who accepted. Invited ones aren't followers, though Matrix and the size cap count them.
    private var followerCount: Int { loaded ? ChannelCounts.followers(members: members.count, invited: invitedPeople.count) : chat.channelFollowers }
    private var permissions: ChatPermissions { ChatPermissions(isChannel: isChannel, level: level) }

    var body: some View {
        let theme = Theme.current
        ScrollView {
            VStack(alignment: .leading, spacing: Metric.tileGap) {
                header
                if let problem {
                    Text(problem).font(Typeface.caption).foregroundStyle(theme.danger.color)
                }
                if reported {
                    Banner(text: "Reported. Thank you. Nothing from this chat was sent with it.")
                }
                changeCard
                peopleCard
                if showingSettings {
                    settingsCard
                    protection
                }
                HeaderPill(isChannel ? "Leave channel" : "Leave chat", expands: true, isDestructive: true) { confirmingLeave = true }
            }
            .padding(Space.s4)
        }
        .pushedHeader(chat.title) {
            HeaderMenu("More", systemImage: "ellipsis") {
                Button(showingSettings ? "Hide chat settings" : "Chat settings", systemImage: "gearshape") {
                    showingSettings.toggle()
                }
                if !isChannel {
                    Button(showingAllMembers ? "Show fewer members" : "All members (\(people.count))", systemImage: "person.3") {
                        showingAllMembers.toggle()
                    }
                }
            }
        }
        .tint(theme.accent.color)
        .task { await reload() }
        .task(id: chat.groupPhotoLocation) {
            guard let location = chat.groupPhotoLocation else { photo = nil; return }
            photo = await messages.groupPhoto(location)
        }
        .sheet(isPresented: $editing, onDismiss: { Task { await reload() } }) {
            GroupDetailsView(chat: chat, messages: messages) { editing = false }
        }
        .sheet(isPresented: $adding, onDismiss: { Task { await reload() } }) {
            InviteToChannelView(model: messages, chat: chat.chatID, members: members.isEmpty ? chat.channelMembers : members.count, invited: invitedPeople.count, isGroup: !isChannel) { adding = false }
        }
        .confirmationDialog(
            isChannel ? "Leave this channel?" : "Leave this group?", isPresented: $confirmingLeave, titleVisibility: .visible
        ) {
            Button("Leave", role: .destructive) {
                Task { if await messages.leave(chat.chatID) { onLeft() } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text([permissions.leaveWarning, "It goes from your list, and you won't get new messages from it unless someone adds you again."]
                .compactMap { $0 }.joined(separator: " "))
        }
        .sheet(isPresented: $reporting) {
            UnifiedReportSheet(
                target: .chat(name: chat.title),
                onReport: { reason in
                    await send(report: reason.sentence)
                },
                onImpersonation: { await send(report: "Reported for impersonation") },
                onClose: { reporting = false }
            )
        }
        .confirmationDialog(
            "Disappearing messages: \(pendingSetting?.label.lowercased() ?? "")?",
            isPresented: Binding(get: { pendingSetting != nil }, set: { if !$0 { pendingSetting = nil } }),
            titleVisibility: .visible, presenting: pendingSetting
        ) { setting in
            Button("Turn on for everyone here") { Task { await chat.setDisappearing(setting) } }
            Button("Cancel", role: .cancel) {}
        } message: { setting in
            Text("\(setting.explanation) Everyone in this chat sees that you turned it on. It can't stop a screenshot or another camera.")
        }
        .confirmationDialog(
            removingMember.map { "Remove \(displayName($0.id)) from this group?" } ?? "",
            isPresented: Binding(get: { removingMember != nil }, set: { if !$0 { removingMember = nil } }),
            titleVisibility: .visible, presenting: removingMember
        ) { member in
            Button("Remove", role: .destructive) { Task { await removeMember(member) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("They stop receiving new messages from this group right away.")
        }
    }

    // MARK: Pieces

    @ViewBuilder private var header: some View {
        let theme = Theme.current
        let size = Space.s8
        VStack(spacing: Space.s2) {
            if let photo {
                OpenedImage(data: photo).scaledToFill().frame(width: size, height: size).clipShape(Circle())
            } else if isChannel {
                TileIconSquare("speaker.wave.2", color: theme.gold.color, size: size)
            } else {
                // Everyone else first, as the chat shows them.
                HStack(spacing: -Space.s3) {
                    ForEach(people.filter { $0.id != ownID }.prefix(3)) { member in
                        PersonFace(photo: messages.people.profile(ofMatrixID: member.id)?.photo, name: displayName(member.id), diameter: size)
                            .overlay { Circle().strokeBorder(theme.surface.color, lineWidth: Metric.selectionOutline) }
                    }
                }
                .frame(minHeight: size)
            }
            if isChannel {
                Text("Broadcast channel · \(ChannelLabels.followers(followerCount))")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
        .accessibilityHidden(!isChannel)
        .frame(maxWidth: .infinity)
    }

    private var people: [ChatMember] { ChatRoster.ordered(members, name: displayName) }

    @ViewBuilder private var changeCard: some View {
        if permissions.canRename || permissions.canAddPeople {
            GlassGroup {
                if permissions.canRename {
                    Button { editing = true } label: { SettingsRow("Name and photo", value: chat.title, hasChevron: false) }
                        .buttonStyle(SoftPress())
                }
                if permissions.canRename && permissions.canAddPeople { RowLine() }
                if permissions.canAddPeople {
                    Button { adding = true } label: {
                        SettingsRow(isChannel ? "Invite followers" : "Add people",
                                    value: loaded ? "\(members.count) of \(isChannel ? ChannelLimits.maxMembers : GroupMembers.limit)" : nil,
                                    hasChevron: false)
                    }
                    .buttonStyle(SoftPress())
                }
            }
        }
    }

    /// What's sealed and who can see what, said where people look for it.
    private var protection: some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            Text(isChannel ? ChatInfoLabels.channelEncrypted : ChatInfoLabels.groupEncrypted)
            Text(isChannel ? ChannelLabels.nameNotEncrypted : "The name and photo aren't end-to-end encrypted.")
            Text(isChannel ? ChannelLabels.followersVisible : ChatInfoLabels.groupMembersVisible)
        }
        .font(Typeface.caption)
        .foregroundStyle(Theme.current.textSecondary.color)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var peopleCard: some View {
        if !loaded {
            GlassGroup { ProgressView().frame(maxWidth: .infinity).padding(.vertical, Space.s3) }
        } else {
            if isChannel, !invitedPeople.isEmpty, permissions.canAddPeople {
                SectionLabel("Invited", sentenceCase: true)
                rows(invitedPeople)
                Text("Invited people count toward the \(ChannelLimits.maxMembers)-person limit until they accept or you take the invite back.")
                    .font(Typeface.caption)
                    .foregroundStyle(Theme.current.textSecondary.color)
            }
            if isChannel { SectionLabel("Admins", sentenceCase: true) }
            if isChannel {
                rows(ChatRoster.admins(members))
            } else {
                let others = people.filter { $0.id != ownID }
                rows(showingAllMembers ? people : Array(others.prefix(3)))
            }
        }
    }

    @ViewBuilder private func rows(_ list: [ChatMember]) -> some View {
        if !list.isEmpty {
            GlassGroup {
                ForEach(Array(list.enumerated()), id: \.element.id) { index, member in
                    if index > 0 { RowLine() }
                    row(member)
                }
            }
        }
    }

    private var settingsCard: some View {
        GlassGroup {
            Menu {
                ForEach(Disappearing.allCases) { setting in
                    Button { choose(setting) } label: {
                        if setting == chat.disappearing { Label(setting.label, systemImage: "checkmark") } else { Text(setting.label) }
                    }
                }
            } label: {
                SettingsRow("Disappearing messages", value: chat.disappearing.label, hasChevron: false)
            }
            RowLine()
            SwitchRow("Mute notifications", isOn: Binding(get: { messages.isRoomMuted(chat.chatID) }, set: { on in
                Task { await messages.setMuted(chat.chatID, on) }
            }))
            RowLine()
            Button { reporting = true } label: { SettingsRow(isChannel ? "Report channel" : "Report chat") }
                .buttonStyle(SoftPress())
        }
    }

    private func choose(_ setting: Disappearing) {
        if setting == .off {
            Task { await chat.setDisappearing(.off) }
        } else if setting != chat.disappearing {
            pendingSetting = setting
        }
    }

    private func row(_ member: ChatMember) -> some View {
        let theme = Theme.current
        let own = member.id == ownID
        let name = own ? "You" : displayName(member.id)
        return HStack(spacing: Space.s3) {
            PersonFace(photo: messages.people.profile(ofMatrixID: member.id)?.photo, name: name)
            Text(name).font(Typeface.tileRow.weight(.semibold)).foregroundStyle(theme.textPrimary.color).lineLimit(1)
                .accessibilityHint("@\(MessagesUsername.display(member.id))")
            Spacer(minLength: Space.s2)
            if member.isOwner || member.isAdmin || member.invited {
                Text(member.isOwner && !isChannel ? "Admin" : member.role).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            }
            if member.invited, isChannel, permissions.canAddPeople {
                Menu {
                    Button("Cancel invite", systemImage: "xmark.circle", role: .destructive) { Task { await cancelInvite(member) } }
                } label: {
                    Chevron().touchTarget()
                }
                .accessibilityLabel("Manage invite for \(name)")
            } else if permissions.canManageAdmins, !own, !member.isOwner, !member.invited {
                Menu {
                    if member.isAdmin {
                        Button("Remove as admin", systemImage: "person.badge.minus") { Task { await setAdmin(member, to: false) } }
                    } else {
                        Button("Make admin", systemImage: "person.badge.shield.checkmark") { Task { await setAdmin(member, to: true) } }
                    }
                    if !isChannel {
                        Divider()
                        Button("Remove from group", systemImage: "person.fill.xmark", role: .destructive) {
                            removingMember = member
                        }
                    }
                } label: {
                    Chevron().touchTarget()
                }
                .accessibilityLabel("Manage \(name)")
            }
        }
        .padding(.vertical, Space.s2)
        .accessibilityElement(children: .contain)
    }

    // MARK: Actions

    private func displayName(_ id: String) -> String { messages.people.name(ofMatrixID: id) }

    private func reload() async {
        members = await chat.loadMembers()
        problem = chat.notice
        chat.notice = nil
        loaded = true
        await messages.people.want(matrixIDs: members.map(\.id))
    }

    private func setAdmin(_ member: ChatMember, to isAdmin: Bool) async {
        if await chat.setAdmin(member.id, to: isAdmin) {
            problem = nil
            await reload()
        } else {
            problem = chat.notice
            chat.notice = nil
        }
    }

    private func cancelInvite(_ member: ChatMember) async {
        if await chat.cancelInvite(member.id) {
            problem = nil
            await reload()
        } else {
            problem = chat.notice
            chat.notice = nil
        }
    }

    private func removeMember(_ member: ChatMember) async {
        if await chat.cancelInvite(member.id) {
            problem = nil
            await reload()
        } else {
            problem = chat.notice
            chat.notice = nil
        }
    }

    private func send(report reason: String) async -> Bool {
        if await chat.report(reason) {
            reported = true
            problem = nil
            return true
        } else {
            problem = chat.notice
            chat.notice = nil
            return false
        }
    }
}

