import SwiftUI
import TotalityUI

/// What a channel's chat says at the top, in place of the usual encryption line.
struct ChannelNote: View {
    let access: ChannelAccess
    let followers: Int
    var invited = 0

    var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s2) {
            Label("Broadcast channel · \(ChannelLabels.followers(followers))\(invited > 0 && access.canInvite ? " · \(invited) invited" : "")", systemImage: "megaphone")
                .font(Typeface.caption.weight(.semibold))
            Text(access.canReact ? ChannelLabels.encrypted : "Posts are end-to-end encrypted. Reactions are off for followers.")
            Text(ChannelLabels.nameNotEncrypted)
            if access.canPost { Text(ChannelLabels.followersVisible) }
        }
        .font(Typeface.caption)
        .foregroundStyle(theme.textSecondary.color)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, Space.s3)
    }
}

struct ChannelFollowerBar: View {
    let react: (String) -> Void

    var body: some View {
        HStack(spacing: Space.s1) {
            ForEach(["❤️", "👍", "😂", "🎉"], id: \.self) { emoji in
                Button(emoji) { react(emoji) }.buttonStyle(SoftPress())
                    .accessibilityLabel("React to latest post with \(emoji)")
            }
        }
        .frame(maxWidth: .infinity, minHeight: Metric.headerButton)
        .neumorphic(.raised, in: Capsule())
        .padding(Space.s4)
    }
}

struct NewChannelView: View {
    let model: MessagesModel
    let onDone: (String?) -> Void
    @State private var name = ""
    @State private var admins = ""
    @State private var followers = ""
    @State private var reactions = true
    @State private var options = false
    @State private var working = false
    @State private var problem: String?
    @State private var created: String?

    var body: some View {
        VStack(spacing: Space.s4) {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    Text("Name").font(Typeface.caption)
                    TextField("Channel name", text: $name).textFieldStyle(.plain).font(Typeface.body).raisedField()
                        .disabled(created != nil)
                    GlassGroup { SwitchRow("Followers can react", isOn: $reactions).disabled(created != nil) }
                    GlassGroup {
                        Button { options.toggle() } label: {
                            SettingsRow("Invite followers", value: model.isPicture && followers.isEmpty ? "All 214" : followers, hasChevron: false)
                        }.buttonStyle(SoftPress())
                    }
                    if options {
                        UsernameField(people: model.people, text: $followers, placeholder: "Followers", label: "Followers", multiple: true, followersOnly: true)
                        UsernameField(people: model.people, text: $admins, placeholder: "Admins (optional)", label: "Admin usernames", multiple: true, followersOnly: true)
                            .disabled(created != nil)
                        Text(ChannelLabels.nameNotEncrypted)
                        Text(ChannelLabels.followersVisible)
                    }
                    Text(admins.isEmpty ? "Only you can post. Up to 500 people." : "Only you and your admins can post. Up to 500 people.")
                        .font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
                    if let problem { Text(problem).font(Typeface.caption).foregroundStyle(Theme.current.danger.color) }
                }
            }.scrollDismissesKeyboard(.interactively)
            if working { ProgressView() }
            else { HeaderPill(created == nil ? "Create" : "Retry invitations", isProminent: true, expands: true, action: start)
                .disabled(GroupName.clean(name) == nil) }
        }
        .padding(Space.s4)
        .disabled(working)
        .sheetHeader("New channel", isCloseDisabled: working, onClose: { onDone(created) }) {
            HeaderMenu("More", systemImage: "ellipsis") {
                Button("Admins and channel privacy") { options = true }
            }
        }
        .interactiveDismissDisabled(working)
        .presentationDetents([.fraction(0.55), .large])
        .presentationDragIndicator(.visible)
        .onAppear { if model.isPicture && name.isEmpty { name = "Ana’s trail notes" } }
    }

    private func start() {
        guard !working else { return }
        if model.isPicture { onDone("sample-ana-notes"); return }
        working = true
        Task {
            defer { working = false }
            if created == nil { created = await model.startChannel(name: name, admins: admins, reactions: reactions) }
            guard let chat = created else { problem = model.notice; return }
            if !followers.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !(await model.invite(followers, toChannel: chat)) {
                problem = "Channel created. " + (model.notice ?? "Couldn’t invite followers.")
                options = true
                return
            }
            onDone(chat)
        }
    }
}

/// Invite followers to a channel by username.
struct InviteToChannelView: View {
    let model: MessagesModel
    let chat: String
    /// Everyone in the room, invited ones included, as the size cap counts them.
    let members: Int
    var invited = 0
    /// A group's "add people" rather than a channel's "invite followers".
    var isGroup = false
    let onDone: () -> Void
    @State private var usernames = ""
    @State private var working = false
    @State private var problem: String?

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    UsernameField(
                        people: model.people, text: $usernames, placeholder: "username, username",
                        label: "Usernames to invite", multiple: true, autofocus: true, followersOnly: !isGroup
                    )
                    Text(summary)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                    if let problem {
                        Text(problem).font(Typeface.caption).foregroundStyle(theme.danger.color)
                    }
                }
                .padding(Space.s4)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Backdrop())
            .sheetHeader(isGroup ? "Add people" : "Invite followers", close: "Cancel", onClose: onDone) {
                if working {
                    ProgressView()
                } else {
                    HeaderPill(isGroup ? "Add" : "Invite", isProminent: true, action: invite)
                        .disabled(usernames.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .tint(theme.accent.color)
        .onChange(of: usernames) { problem = nil }
    }

    private var summary: String {
        if isGroup {
            return "\(ChatInfoLabels.memberCount(members)). Room for \(max(0, GroupMembers.limit - members)) more. Each person gets a request to accept."
        }
        let pending = invited > 0 ? ", and \(invited) invited" : ""
        return "\(ChannelInviteRule.line) \(ChannelLabels.followers(ChannelCounts.followers(members: members, invited: invited)))\(pending). Room for \(ChannelLimits.room(members: members)) more, counting people invited. Each person gets a request to accept."
    }

    private func invite() {
        guard !working else { return }
        working = true
        Task {
            let ok = isGroup
                ? await model.addPeople(usernames, toGroup: chat, current: members)
                : await model.invite(usernames, toChannel: chat)
            working = false
            if ok {
                onDone()
            } else {
                problem = model.notice
                model.notice = nil
            }
        }
    }
}
