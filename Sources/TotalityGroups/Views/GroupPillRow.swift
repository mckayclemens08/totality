import SwiftUI
import TotalityCore
import TotalityUI

/// Home presents one removal in its notice slot, below the fixed group pills.
public struct GroupRemovalNotice: View {
    private let model: GroupsModel
    let removal: GroupsModel.Removal

    public init?(model: GroupsModel) {
        guard let first = model.removals.first else { return nil }
        self.model = model
        removal = first
    }

    func dismiss() { model.dismiss(removal) }

    public var body: some View {
        HStack(spacing: Space.s3) {
            Text("You're no longer in \(removal.name)")
                .font(Typeface.body)
                .foregroundStyle(Theme.current.textPrimary.color)
            Spacer(minLength: 0)
            HeaderPill("Dismiss", systemImage: "xmark", iconOnly: true) { dismiss() }
        }
        .itemCard()
    }
}

/// Encrypted on-device snapshot copy of a single Home group pill (HOME-17 / Closing 37).
public struct GroupPillCopy: Codable, Equatable, Sendable, Identifiable {
    public var id: String { room }
    public let room: String
    public let name: String
    public let unread: Int

    public init(room: String, name: String, unread: Int) {
        self.room = room
        self.name = name
        self.unread = unread
    }
}

extension GroupsModel {
    public var homePillsCopy: [GroupPillCopy] {
        visibleGroups.map { GroupPillCopy(room: $0.room, name: $0.name, unread: unreadCount($0)) }
    }

    /// Merges live pills with saved pills so rooms whose history failed to load never vanish from
    /// the saved snapshot, while deliberate leaves and hides take effect immediately (HOME-17 / Closing 48).
    nonisolated public static func mergedHomePills(
        live: [GroupPillCopy],
        saved: [GroupPillCopy],
        unresolvedRooms: Set<String>,
        hiddenRooms: Set<String>
    ) -> [GroupPillCopy] {
        let liveIDs = Set(live.map(\.room))
        let kept = saved.filter { !liveIDs.contains($0.room) && unresolvedRooms.contains($0.room) && !hiddenRooms.contains($0.room) }
        return live + kept
    }

    public func mergedHomePills(saved: [GroupPillCopy]) -> [GroupPillCopy] {
        Self.mergedHomePills(
            live: homePillsCopy,
            saved: saved,
            unresolvedRooms: unresolvedRooms,
            hiddenRooms: hiddenRooms
        )
    }
}

/// Shown on Home's very first frame before `GroupsModel` is constructed (HOME-17 / Closing 37 & 41).
public struct SavedGroupPillRow: View {
    let pills: [GroupPillCopy]
    let onSelect: (String) -> Void
    let onAdd: () -> Void
    let onActivity: (() -> Void)?

    public init(
        pills: [GroupPillCopy],
        onSelect: @escaping (String) -> Void = { _ in },
        onAdd: @escaping () -> Void = {},
        onActivity: (() -> Void)? = nil
    ) {
        self.pills = pills
        self.onSelect = onSelect
        self.onAdd = onAdd
        self.onActivity = onActivity
    }

    public var body: some View {
        HStack(spacing: Space.s2) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Space.s2) {
                    FilterPill("Home", isSelected: true) {}
                    ForEach(pills) { pill in
                        FilterPill(pill.name, badge: pill.unread, isSelected: false) { onSelect(pill.room) }
                    }
                }
                .padding(.vertical, Space.s2)
                .padding(.trailing, Space.s5)
            }
            .modifier(PillRowEdge())
            .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: onAdd) {
                Image(systemName: "plus")
                    .font(Typeface.body.weight(.medium))
                    .foregroundStyle(Theme.current.textPrimary.color)
                    .fixedIcon()
                    .frame(width: Metric.headerButton, height: Metric.headerButton)
                    .neumorphic(.subtle, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(SoftPress())
            .accessibilityLabel("Add")

            if let onActivity {
                ActivityButton(action: onActivity)
            }
        }
        .foregroundStyle(Theme.current.textPrimary.color)
    }
}

/// The row of pills at the top of Home: Home, each group, invites waiting, then + (mockup screen 1).
/// `selected` is the group shown in place of Home's tiles, or nil for Home.
public struct GroupPillRow: View {
    let model: GroupsModel
    @Binding var selected: String?
    var savedPills: [GroupPillCopy] = []
    var onNewMessage: (() -> Void)? = nil
    var onActivity: (() -> Void)? = nil
    var dismissedInvites: Binding<Set<String>>? = nil
    /// Where they were when they pressed Join.
    @State private var joinedFrom: String?
    @State private var explaining: String?

    public init(
        model: GroupsModel,
        selected: Binding<String?>,
        savedPills: [GroupPillCopy] = [],
        onNewMessage: (() -> Void)? = nil,
        onActivity: (() -> Void)? = nil,
        dismissedInvites: Binding<Set<String>>? = nil
    ) {
        self.model = model
        _selected = selected
        self.savedPills = savedPills
        self.onNewMessage = onNewMessage
        self.onActivity = onActivity
        self.dismissedInvites = dismissedInvites
    }

    public var body: some View {
        @Bindable var model = model
        pills
        .onAppear { model.onNewMessage = onNewMessage }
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
        .sheet(isPresented: $model.joiningWithLink) {
            JoinGroupLinkSheet(model: model) { model.joiningWithLink = false }
        }
        .onChange(of: model.incomingInviteURL, initial: true) { _, url in
            guard let url else { return }
            model.incomingInviteURL = nil
            // A group they're already in opens from wherever they were when they opened the link.
            joinedFrom = selected
            let opened = model.openedLink ?? OpenedInviteLink(model: model)
            model.openedLink = opened
            Task { await opened.open(url.absoluteString) }
        }
        // An invitation that a link asked for is one they already said yes to.
        .task(id: model.askedFor) { await model.joinAskedFor() }
        .onChange(of: model.joining) { _, joining in if joining != nil { joinedFrom = selected } }
        .onChange(of: model.groupToOpen, initial: true) { _, room in
            guard let room else { return }
            model.groupToOpen = nil
            if model.openedLink?.groupRoom == room { model.openedLink?.close() }
            // Opens it, unless they went to another group in the meantime.
            if selected == nil || selected == joinedFrom { choose(room) }
            // The first group is when alerts start to matter, so iOS asks here and not at launch.
            Task { await NotificationHub.shared.askPermission() }
        }
    }

    private var pills: some View {
        HStack(spacing: Space.s2) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Space.s2) {
                    FilterPill("Home", isSelected: selected == nil) { choose(nil) }
                    let visible = model.visibleGroups
                    ForEach(visible) { group in
                        FilterPill(group.name, badge: model.unreadCount(group), isSelected: selected == group.room) { choose(group.room) }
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
                    ForEach(model.keptPills(saved: savedPills)) { pill in
                        FilterPill(pill.name, badge: pill.unread, isSelected: selected == pill.room) { choose(pill.room) }
                    }
                    // A group this person was taken out of keeps its pill until the notice is closed.
                    ForEach(model.removedRooms, id: \.room) { removed in
                        FilterPill(removed.name, isSelected: selected == removed.room) { choose(removed.room) }
                    }
                    if visible.count < model.groups.count {
                        FilterPill("Hidden", isSelected: false) { model.showingHidden = true }
                    }
                    // On Home the invitations are cards under the greeting.
                    if selected != nil, !model.invites.isEmpty {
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
                }
                .padding(.vertical, Space.s2)
                .padding(.trailing, Space.s5)
            }
            // Fade the right edge cleanly before + so wide pill rows never cut off abruptly (Closing 39).
            .modifier(PillRowEdge())
            .frame(maxWidth: .infinity, alignment: .leading)

            // In a group the + is that group's Add; its menu keeps everything below.
            if let room = selected, let group = model.group(room), !model.addChoices(in: group).isEmpty {
                HeaderButton("Add to \(group.name)", systemImage: "plus") { model.addingTo = room }
            } else {
            Menu {
                Button("New group", systemImage: "person.3") { model.makingGroup = true }
                Button("Join with a link", systemImage: "link") {
                    model.joiningWithLink = true
                }
                if let onNewMessage {
                    Button("New message", systemImage: "bubble.left", action: onNewMessage)
                }
                let hiddenGroups = model.groups.filter { model.hiddenRooms.contains($0.room) }
                if !hiddenGroups.isEmpty {
                    Section("Hidden groups") {
                        ForEach(hiddenGroups) { group in
                            Button("Show \(group.name)", systemImage: "eye") {
                                model.setHidden(false, room: group.room)
                            }
                        }
                    }
                }
                let hiddenInvites = model.invites.filter { dismissedInvites?.wrappedValue.contains($0.room) == true }
                if !hiddenInvites.isEmpty {
                    Button("Show dismissed invites (\(hiddenInvites.count))", systemImage: "envelope") {
                        dismissedInvites?.wrappedValue.removeAll()
                        model.answeringInvites = true
                    }
                }
            } label: {
                Image(systemName: "plus")
                    .font(Typeface.body.weight(.medium))
                    .foregroundStyle(Theme.current.textPrimary.color)
                    .fixedIcon()
                    .frame(width: Metric.headerButton, height: Metric.headerButton)
                    .neumorphic(.subtle, in: Circle())
                    .contentShape(Circle())
            }
            .accessibilityLabel("Add")
            }

            if let onActivity {
                ActivityButton(action: onActivity)
            }
        }
        // Names, channels, unread counts and invites change in rooms Home doesn't watch one by one, so it
        // looks again every minute while it's showing.
        .task {
            #if DEBUG
            if DebugSampleAssets.isSample { return }
            #endif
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
        .sheet(isPresented: Binding(get: { model.answeringInvites }, set: {
            model.answeringInvites = $0
            if !$0 { model.requestedInviteRoom = nil }
        })) {
            GroupInvitesView(model: model) {
                model.answeringInvites = false
                model.requestedInviteRoom = nil
            }
                .halfSheet()
                // Answering the last one closes the sheet.
                .onChange(of: model.invites.isEmpty && model.joining == nil) { _, answered in
                    if answered {
                        model.answeringInvites = false
                        model.requestedInviteRoom = nil
                    }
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

/// Groups you've been invited to, over whatever is open. On Home the same cards are on the page.
struct GroupInvitesView: View {
    let model: GroupsModel
    let onDone: () -> Void

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.s3) {
                        if model.invites.isEmpty {
                            EmptyCard("No invites", systemImage: "person.3")
                        } else {
                            ForEach(model.invites) { invite in
                                GroupInviteCard(model: model, invite: invite)
                                    .id("invite-\(invite.room)")
                                    .overlay(
                                        RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                                            .stroke(
                                                model.requestedInviteRoom == invite.room ? theme.accent.color : Color.clear,
                                                lineWidth: 2
                                            )
                                    )
                            }
                        }
                    }
                    .padding(Space.s4)
                }
                .onChange(of: model.requestedInviteRoom, initial: true) { _, room in
                    guard let room else { return }
                    withMotion(Motion.smooth) {
                        proxy.scrollTo("invite-\(room)", anchor: .center)
                    }
                }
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

/// Fades a row of pills out before the buttons at its right, and leaves room for the pills' shadows.
private struct PillRowEdge: ViewModifier {
    func body(content: Content) -> some View {
        content
            .scrollClipDisabled()
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black, location: 0.90),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .padding(.vertical, -Space.s6)
                .padding(.leading, -Space.s4)
            }
    }
}
