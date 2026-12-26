import SwiftUI
import TotalityCore
import TotalityUI

/// The row of pills at the top of Home: Home, each group, invites waiting, then + (mockup screen 1).
/// `selected` is the group shown in place of Home's tiles, or nil for Home.
public struct GroupPillRow: View {
    let model: GroupsModel
    @Binding var selected: String?
    @State private var joiningWithLink = false
    @State private var incomingLinkInput: String?
    @State private var explaining: String?

    public init(model: GroupsModel, selected: Binding<String?>) {
        self.model = model
        _selected = selected
    }

    public var body: some View {
        @Bindable var model = model
        VStack(spacing: Space.s3) {
            pills
            if selected == nil {
                ForEach(model.removals) { removal in
                    HStack(spacing: Space.s3) {
                        Text("You're no longer in \(removal.name)")
                            .font(Typeface.body)
                            .foregroundStyle(Theme.current.textPrimary.color)
                        Spacer(minLength: 0)
                        HeaderPill("Dismiss", systemImage: "xmark", iconOnly: true) {
                            model.dismiss(removal)
                        }
                    }
                    .itemCard()
                }
            }
        }
        .foregroundStyle(Theme.current.textPrimary.color)
        .confirmationDialog("Show on Home", isPresented: $model.showingHidden, titleVisibility: .visible) {
            ForEach(model.groups.filter { model.hiddenRooms.contains($0.room) }) { group in
                Button(group.name) { model.setHidden(false, room: group.room) }
            }
        }
        .sheet(isPresented: $model.makingGroup) {
            NewGroupView(model: model) { room in
                model.makingGroup = false
                if let room { choose(room) }
            }
        }
        .sheet(isPresented: $joiningWithLink) {
            JoinGroupLinkSheet(model: model, initialInput: incomingLinkInput) {
                joiningWithLink = false
                incomingLinkInput = nil
            }
        }
        .onChange(of: model.incomingInviteURL, initial: true) { _, url in
            guard let url else { return }
            incomingLinkInput = url.absoluteString
            model.incomingInviteURL = nil
            joiningWithLink = true
        }
    }

    private var pills: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Space.s2) {
                FilterPill("Home", isSelected: selected == nil) { choose(nil) }
                let visible = model.visibleGroups
                ForEach(visible) { group in
                    FilterPill(pillTitle(group), isSelected: selected == group.room) { choose(group.room) }
                        .accessibilityLabel(accessibilityTitle(group))
                        .contextMenu {
                            Button("Move left", systemImage: "arrow.left") { model.movePill(group.room, by: -1) }
                                .disabled(group.room == visible.first?.room)
                            Button("Move right", systemImage: "arrow.right") { model.movePill(group.room, by: 1) }
                                .disabled(group.room == visible.last?.room)
                            Button("Hide", systemImage: "eye.slash") {
                                if selected == group.room { choose(nil) }
                                model.setHidden(true, room: group.room)
                            }
                            if model.muting != nil { GroupMuteButton(model: model, group: group) }
                        }
                }
                if visible.count < model.groups.count {
                    FilterPill("Hidden", isSelected: false) { model.showingHidden = true }
                }
                if !model.invites.isEmpty {
                    FilterPill(model.invites.count == 1 ? "1 invite" : "\(model.invites.count) invites", isSelected: false) {
                        model.answeringInvites = true
                    }
                }
                switch model.phase {
                case .unavailable(let reason):
                    FilterPill("Groups unavailable", isSelected: false) { explaining = reason }
                case .ready where model.isIncomplete:
                    FilterPill("Didn't fully load", isSelected: false) {
                        explaining = "Some groups or channels didn’t load."
                    }
                case .loading, .ready, .unavailable:
                    // Groups appear once Messages has connected; until then the row is Home and +, which makes
                    // or joins a group, so there's no empty-state tile (owner, 2026-12-18).
                    EmptyView()
                }
                // The same pill as the rest of the row, so they line up (mockup screen 1).
                Menu {
                    Button("New group", systemImage: "person.3") { model.makingGroup = true }
                    Button("Join with a link", systemImage: "link") {
                        incomingLinkInput = nil
                        joiningWithLink = true
                    }
                } label: {
                    Text("+")
                        .font(Typeface.callout)
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundStyle(Theme.current.textSecondary.color)
                        .padding(.horizontal, Space.s4)
                        .padding(.vertical, Space.s2)
                        .neumorphic(.subtle, in: Capsule())
                        .contentShape(Capsule())
                }
                .accessibilityLabel("Add group")
            }
            // Room for the pills' shadows above and below only, so the first one starts where the tiles do.
            .padding(.vertical, Space.s2)
        }
        .scrollClipDisabled()
        // Names, channels, unread counts and invites change in rooms Home doesn't watch one by one, so it
        // looks again every minute while it's showing.
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: AppRefresh.every)
                if !Task.isCancelled, model.phase != .loading { await model.load() }
            }
        }
        .alert("Groups", isPresented: Binding(get: { explaining != nil }, set: { if !$0 { explaining = nil } })) {
            Button("Try again") { Task { await model.load() } }
            Button("OK", role: .cancel) {}
        } message: {
            Text(explaining ?? "")
        }
        .sheet(isPresented: Binding(get: { model.answeringInvites }, set: { model.answeringInvites = $0 })) {
            GroupInvitesView(model: model, selected: $selected) { model.answeringInvites = false }
                .halfSheet()
                // Answering the last one closes the sheet.
                .onChange(of: model.invites.isEmpty && model.joining == nil) { _, answered in
                    if answered { model.answeringInvites = false }
                }
        }
        .onChange(of: model.groups.map(\.room)) { _, rooms in
            // A group you left or were removed from goes back to Home.
            if let selected, !rooms.contains(selected) { choose(nil) }
        }
    }

    private func choose(_ room: String?) {
        withMotion(Motion.smooth) { selected = room }
    }

    private func pillTitle(_ group: Group) -> String {
        let count = model.unreadCount(group)
        return count > 0 ? "\(group.name)  \(min(count, 99))" : group.name
    }

    private func accessibilityTitle(_ group: Group) -> String {
        let count = model.unreadCount(group)
        return count > 0 ? "\(group.name), \(count) unread" : group.name
    }
}

/// Groups you've been invited to. Their names are encrypted, so until you join, only who asked shows.
struct GroupInvitesView: View {
    let model: GroupsModel
    @Binding var selected: String?
    let onDone: () -> Void

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    if let joining = model.joining {
                        ProgressView(model.verifiedLinkInvites[joining] == nil ? "Joining the group and its channels…" : "Joining…")
                            .font(Typeface.body)
                            .itemCard()
                    } else if model.invites.isEmpty {
                        EmptyCard("No invites", systemImage: "person.3")
                    } else {
                        ForEach(model.invites) { invite in
                            let linkInvite = model.verifiedLinkInvites[invite]
                            let verifiedRole = model.inviteRoles[invite]
                            let partial = model.pendingChannels.contains(invite)
                            let verified = model.confirmedInvites.contains(invite)
                            // An admin's phone adds a link joiner's channels after they join, so waiting isn't a failure.
                            let waiting = model.waitsForAdmin(invite)
                            let failed = partial || model.failedJoins.contains(invite) || !verified
                            VStack(alignment: .leading, spacing: Space.s3) {
                                if let linkInvite {
                                    Text(partial ? "You joined \(linkInvite.groupName)." : "You're invited to \(linkInvite.groupName).")
                                        .font(Typeface.headline)
                                        .foregroundStyle(theme.textPrimary.color)
                                    if let sender = invite.inviter {
                                        Text("@\(sender)").font(Typeface.callout)
                                    }
                                } else if let handle = invite.inviter {
                                    Text("@\(handle) invited you" + (verifiedRole.map { " · \($0.name)" } ?? ""))
                                        .font(Typeface.headline)
                                        .foregroundStyle(theme.textPrimary.color)
                                }
                                if model.failedDecline == invite {
                                    StateBanner("Couldn’t decline this invitation.", systemImage: "exclamationmark.circle")
                                } else if waiting {
                                    StateBanner("Its channels appear once an admin's phone adds you.", systemImage: "clock")
                                } else if partial {
                                    StateBanner("Couldn’t finish joining the group and its channels.", systemImage: "exclamationmark.circle")
                                } else if model.failedJoins.contains(invite), verified {
                                    StateBanner("Couldn’t join this group.", systemImage: "exclamationmark.circle")
                                } else if failed {
                                    StateBanner("Couldn’t verify this invitation.", systemImage: "exclamationmark.circle")
                                }
                                HStack(spacing: Space.s3) {
                                    if !partial {
                                        HeaderPill("Decline") { Task { await model.decline(invite) } }
                                    }
                                    let acceptLabel = waiting ? "Check again" : failed ? "Try again" : (linkInvite != nil ? "Join" : "Accept")
                                    HeaderPill(acceptLabel, isProminent: true) {
                                        Task {
                                            if !verified && !partial {
                                                await model.load()
                                            } else {
                                                let before = selected
                                                await model.accept(invite)
                                                // Opens it, unless they went somewhere else in the meantime.
                                                if selected == before, model.group(invite.room) != nil, !model.pendingChannels.contains(invite) {
                                                    withMotion(Motion.smooth) { selected = invite.room }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                            .multilineTextAlignment(.leading)
                            .disabled(model.isWorking || model.refreshing)
                            .itemCard()
                        }
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop().ignoresSafeArea())
            .sheetHeader("Group invites", close: "Done", onClose: onDone)
        }
    }
}

struct GroupMuteButton: View {
    let model: GroupsModel
    let group: Group

    var body: some View {
        let muted = model.groupMuted(group)
        Button(muted ? "Unmute group" : "Mute group", systemImage: muted ? "bell" : "bell.slash") {
            Task { await model.muteGroup(group, muted: !muted) }
        }
        .disabled(model.updatingMutes)
    }
}
