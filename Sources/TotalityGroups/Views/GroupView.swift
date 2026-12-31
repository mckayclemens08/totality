import SwiftUI
import TotalityCore
import TotalityUI

/// A group opened from its pill, in place of Home's tiles.
public struct GroupView: View {
    let model: GroupsModel
    let group: Group
    @State private var afterHandover = false
    @State private var showingPeople = false
    @State private var showingRoles = false
    @State private var sheet: Sheet?
    @State private var calendarRoom: String?
    @State private var docsRoom: String?
    @State private var agentsRoom: String?
    @State private var addingChannel = false
    @State private var editingChannel: GroupChannel?
    @State private var deletingChannel: GroupChannel?
    @State private var confirmingLeave = false
    @State private var confirmingDelete = false
    @State private var pendingWiki: WikiPagePlace?
    @State private var wikiPage: WikiPagePlace?
    @State private var linkOpens: String?
    /// The folder open in Docs, and the rows chosen there. Either takes over the page.
    @State private var docPath: [String] = []
    @State private var chosenDocs: Set<String>?

    enum Sheet: String, Identifiable {
        case availability, settings, ownerLeave, search, export, deleting, newOwner, notifications
        var id: String { rawValue }
    }

    public init(model: GroupsModel, group: Group) {
        self.model = model
        self.group = group
    }

    @Environment(\.isOffline) private var isOffline

    private var ownRole: GroupRole? { model.ownRole(in: group) }

    /// Whether Docs is showing a folder or choosing, with a header of its own.
    private var isFullPage: Bool { docsRoom == group.room && (!docPath.isEmpty || chosenDocs != nil) }

    /// Chat always. Another tab shows when it has something in it, this person can add there,
    /// or it's the one open. What isn't known yet counts as something.
    static func shownTabs(docs: Bool, calendar: Bool, forum: Bool, agents: Bool, open: String) -> [String] {
        [("Chat", true), ("Docs", docs), ("Calendar", calendar), ("Forum", forum), ("Agents", agents)]
            .filter { $0.1 || $0.0 == open }.map(\.0)
    }

    private var tabs: [String] {
        let unknown = model.isSaved(group) || group.listingIncomplete
        let owner = ownRole == .owner
        let calendar = group.channels.first { $0.kind == .calendar }
        let forum = group.channels.first { $0.kind == .forum }
        return Self.shownTabs(
            docs: unknown || !group.docs.isEmpty || group.channels.contains { $0.kind == .wiki } || model.canCreateDocs(in: group),
            calendar: unknown || (calendar != nil && model.calendars[group.room]?.items.isEmpty != true) || model.canAddEvent(in: group),
            forum: unknown || forum.map { model.readForums[$0.room]?.items.isEmpty != true || model.canWrite(.forum, in: group) } ?? owner,
            agents: model.showsAgents(in: group), open: openTab.wrappedValue)
    }

    public var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s4) {
            if !isFullPage { header }

            if isOffline { OfflineLine() }

            if let notice = model.shownNotice {
                StateBanner(notice, systemImage: "exclamationmark.circle")
                    .onTapGesture { model.notice = nil }
            }

            if let closed = closedTab {
                if closed.isSettled { EmptyCard("Your role can’t open \(closed.name)", systemImage: "lock") }
                else { EmptyCard("Changing to no access to \(closed.name)", systemImage: "clock") }
            } else if model.showingForum == group.room {
                ForumView(model: model, group: group).id(group.room)
            } else if calendarRoom == group.room {
                GroupCalendarView(model: model, group: group).id(group.room)
            } else if agentsRoom == group.room, model.showsAgents(in: group) {
                GroupAgentsView(model: model, group: group).id(group.room)
            } else if docsRoom == group.room {
                GroupDocsView(model: model, group: group, path: $docPath, chosen: $chosenDocs, wikiPage: $wikiPage).id(group.room)
            } else {
                channelList
            }
        }
        .modifier(docsRouting)
        .navigationDestination(isPresented: $showingPeople) {
            GroupMembersView(model: model, group: group)
        }
        .navigationDestination(isPresented: $showingRoles) {
            GroupRolesView(model: model, group: group)
        }
        .navigationDestination(item: $wikiPage) { place in
            WikiScreen(model: model, group: group, start: place)
        }
        .onChange(of: model.requestedHandover, initial: true) {
            if model.takeHandoverRequest(for: group) { sheet = .newOwner }
        }
        .sheet(item: $sheet, onDismiss: {
            if afterHandover {
                afterHandover = false
                showingPeople = true
            }
            if let pendingWiki {
                self.pendingWiki = nil
                wikiPage = pendingWiki
            }
            if let linkOpens {
                self.linkOpens = nil
                model.openingDoc = linkOpens
            }
        }) { sheet in
            switch sheet {
            case .search:
                GroupSearchView(model: model, group: group, openWiki: { page in
                    pendingWiki = page
                    self.sheet = nil
                }) { room in
                    showDocument(room)
                    self.sheet = nil
                }
            case .ownerLeave:
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.s4) {
                        Text("You own \(group.name)")
                            .font(Typeface.screenTitle)
                            .foregroundStyle(theme.textPrimary.color)
                            .accessibilityAddTraits(.isHeader)
                        Text("An owner can’t leave. Hand the group to someone else first, or delete it for everyone.")
                            .font(Typeface.callout)
                            .foregroundStyle(theme.textSecondary.color)
                        if model.canHandOver(group) {
                            HeaderPill("Hand over group", isProminent: true, expands: true) { self.sheet = .newOwner }
                        }
                        HeaderPill("Close", expands: true) { self.sheet = nil }
                    }
                    .padding(Space.s4)
                }
                .background(Backdrop().ignoresSafeArea())
                .halfSheet()
            case .newOwner: NewOwnerView(model: model, group: group, onInvite: { afterHandover = true; self.sheet = nil }) { self.sheet = nil }
            case .availability: GroupAvailabilityView(model: model, group: group) { self.sheet = nil }
            case .settings: GroupSettingsView(model: model, group: group) { self.sheet = nil }
            case .notifications: GroupNotificationsSheet(model: model, group: group) { self.sheet = nil }
            case .export: GroupExportView(model: model, group: group) { self.sheet = nil }
            case .deleting: GroupDeletingView(model: model, group: group) { self.sheet = nil }
            }
        }
        .confirmationDialog("Delete \(group.name)?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete group", role: .destructive) { sheet = .deleting }
        } message: {
            Text("Everyone loses access to the group and its channels.\(group.articlesPage == nil ? "" : " Its articles are taken down.") This can't be undone. Saved copies may remain.")
        }
        .sheet(item: Binding(
            get: { model.linkedDoc?.group == group.room ? model.linkedDoc : nil },
            set: { if $0 == nil { model.linkedDoc = nil } }
        ), onDismiss: {
            // The doc opens only once the link sheet has gone, so the two sheets never overlap.
            if let linkOpens {
                self.linkOpens = nil
                model.openingDoc = linkOpens
            }
        }) { link in
            RestrictedDocumentView(model: model, link: link, onOpen: { doc in
                showDocument(doc.room)
                model.linkedDoc = nil
            }, onDone: { model.linkedDoc = nil })
        }
        .sheet(item: Binding(
            get: { model.askReview?.room == group.room ? model.askReview : nil },
            set: { if $0 == nil { model.askReview = nil } }
        )) { request in
            switch request.screen {
            case .time(let draft):
                NewAgentJobSheet(model: model, group: group, draft: draft) { model.askReview = nil }
            case .overlap(let id):
                AgentJobSheet(model: model, group: group, id: id, onEdit: { draft in
                    model.askReview = GroupAskReview(room: group.room, screen: .time(draft))
                }, onClose: { model.askReview = nil })
            case .update(let people, let text):
                NewUpdateSheet(model: model, group: group, question: text, people: people) { model.askReview = nil }
            case .sources(let question):
                GroupAskView(model: model, group: group, question: question) { model.askReview = nil }
            }
        }
        .onAppear { model.appeared() }
        .onDisappear { model.disappeared() }
        .onChange(of: model.documentDraft?.room, initial: true) {
            guard model.documentDraft?.room == group.room else { return }
            showDocs()
        }
        .onChange(of: model.requestedCalendarEvent?.event, initial: true) {
            guard model.requestedCalendarEvent?.group == group.room else { return }
            model.showingForum = nil
            agentsRoom = nil
            docsRoom = nil
            calendarRoom = group.room
        }
        .sheet(isPresented: Binding(get: { model.eventDraft?.room == group.room }, set: { if !$0 { model.eventDraft = nil } })) {
            GroupEventEditor(model: model, group: group, title: model.eventDraft?.title ?? "")
        }
        .sheet(isPresented: $addingChannel) {
            ChannelEditor(model: model, group: group)
        }
        .sheet(item: $editingChannel) { channel in
            ChannelEditor(model: model, group: group, channel: channel)
        }
        .confirmationDialog(deletingChannel.map { ChannelEditor.confirmation($0.name) } ?? "", isPresented: Binding(
            get: { deletingChannel != nil }, set: { if !$0 { deletingChannel = nil } }
        ), titleVisibility: .visible, presenting: deletingChannel) { channel in
            Button("Delete channel", role: .destructive) { Task { _ = await model.deleteChannel(channel, in: group) } }
        }
        .confirmationDialog("Leave \(group.name)?", isPresented: $confirmingLeave, titleVisibility: .visible) {
            Button("Leave", role: .destructive) { Task { await model.leave(group) } }
        } message: {
            Text("You'll stop getting its messages. What you wrote stays. To come back, someone will need to invite you again.")
        }
    }

    @ViewBuilder private var header: some View {
        let theme = Theme.current
        HStack(alignment: .firstTextBaseline, spacing: Space.s3) {
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(group.name)
                    .font(Typeface.display)
                    .foregroundStyle(theme.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                Text(summary)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            Spacer(minLength: Space.s2)
            HeaderButton("Search group", systemImage: "magnifyingglass") { sheet = .search }
            HeaderMenu("More for \(group.name)", systemImage: "ellipsis") {
                Button("People", systemImage: "person.2") { showingPeople = true }
                if model.muting != nil { Button("Notifications", systemImage: "bell") { sheet = .notifications } }
                if model.showingForum == group.room {
                    Picker("Sort topics", selection: Binding(get: { model.forumSort }, set: { model.forumSort = $0 })) {
                        ForEach([Forum.Filter.popular, .new, .unanswered], id: \.self) { Text($0.rawValue).tag($0) }
                    }
                }
                if model.agentsAvailable(in: group) {
                    Button("Who’s free", systemImage: "clock") { sheet = .availability }
                }
                if model.agentsAvailable(in: group) {
                    Toggle(isOn: Binding(get: { model.askOn.contains(group.room) }, set: { on in
                        Task { await model.setAskOn(on, in: group) }
                        if on { agentsRoom = group.room; calendarRoom = nil; docsRoom = nil; model.showingForum = nil }
                    })) {
                        Label("Use Ask in this group", systemImage: "sparkles")
                    }
                }
                if ownRole?.manages == true {
                    Button("Roles", systemImage: "person.2.badge.gearshape") { showingRoles = true }
                    Button("Settings", systemImage: "gearshape") { sheet = .settings }
                    Button("Export", systemImage: "square.and.arrow.up") { sheet = .export }
                }
                if model.canHandOver(group) {
                    Button("Hand over group", systemImage: "arrow.left.arrow.right") { sheet = .newOwner }
                }
                if ownRole == .owner {
                    Button("Delete group", systemImage: "trash", role: .destructive) { confirmingDelete = true }
                }
                Button("Leave \(group.name)", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                    if ownRole == .owner { sheet = .ownerLeave }
                    else { confirmingLeave = true }
                }
                // Who owns it isn't known until the group has been read.
                .disabled(model.isSaved(group))
            }
        }

        GroupHandoverBanner(model: model, group: group, onChoose: { sheet = .newOwner }, onLeave: { confirmingLeave = true })

        WordTabs(tabs, selection: openTab) { $0 == "Agents" ? "Ask" : $0 }
    }

    /// What the pills, Activity and the Add sheet ask of this page.
    private var docsRouting: some ViewModifier {
        GroupDocsRouting(model: model, group: group, isFullPage: isFullPage, path: $docPath, chosen: $chosenDocs,
                         showDocs: showDocs, addChannel: { addingChannel = true })
    }

    private func showDocs() {
        model.showingForum = nil
        calendarRoom = nil
        agentsRoom = nil
        docsRoom = group.room
    }

    private func showDocument(_ room: String) {
        showDocs()
        linkOpens = room
    }

    private var summary: String {
        let people = group.members.filter { !$0.isInvited }.count
        let label = people == 1 ? "1 member" : "\(people) members"
        return [label, model.shownRoleName(in: group)].compactMap { $0 }.joined(separator: " · ")
    }

    /// The open tab, when this person's role has no access to it.
    private var closedTab: (name: String, isSettled: Bool)? {
        let kind: ChannelKind? = model.showingForum == group.room ? .forum : calendarRoom == group.room ? .calendar : nil
        guard let kind, let channel = group.channels.first(where: { $0.kind == kind }), !model.opens(channel, in: group) else { return nil }
        return ("the \(kind.rawValue)", model.isSettled(channel, in: group))
    }

    /// Which tab is open. Each is kept by room, so another group starts at its chat.
    private var openTab: Binding<String> {
        let room = group.room
        return Binding {
            if model.showingForum == room { return "Forum" }
            if calendarRoom == room { return "Calendar" }
            if agentsRoom == room { return "Agents" }
            return docsRoom == room ? "Docs" : "Chat"
        } set: { tab in
            model.showingForum = tab == "Forum" ? room : nil
            calendarRoom = tab == "Calendar" ? room : nil
            agentsRoom = tab == "Agents" ? room : nil
            docsRoom = tab == "Docs" ? room : nil
        }
    }

    @ViewBuilder
    private var channelList: some View {
        let theme = Theme.current
        let channels = model.shownChannels(of: group).filter { $0.kind == .text && model.opens($0, in: group) }
        let closed = group.channels.filter { $0.kind == .text && !model.opens($0, in: group) }
        VStack(alignment: .leading, spacing: Space.s2) {
            ForEach(model.pendingDeletions(in: group)) { channel in
                HStack(spacing: Space.s2) {
                    let remaining = model.unfinishedDeletions[channel.room] ?? []
                    Text(remaining.isEmpty ? "Finish deleting #\(channel.name)" :
                        "Still in #\(channel.name): " + remaining.map { "@\($0)" }.joined(separator: ", "))
                        .font(Typeface.callout)
                    Spacer()
                    HeaderPill("Try again") {
                        Task { _ = await model.deleteChannel(channel, in: group) }
                    }
                    .disabled(model.isWorking)
                }
                .itemCard()
            }
            switch model.channelState(in: group) {
            case .loading:
                ProgressView("Opening channels…")
                    .font(Typeface.body)
                    .itemCard()
            case .failed:
                EmptyCard("Couldn’t load channels.", systemImage: "exclamationmark.circle") {
                    HeaderPill("Try again", isProminent: true) { Task { await model.load() } }
                }
            case .ready:
                if channels.isEmpty && closed.isEmpty && group.roles.requests.isEmpty {
                    EmptyCard(group.channels.contains { $0.kind == .text } ? "No channels for you yet" : "No channels yet",
                              systemImage: "number")
                }
            }
            if !channels.isEmpty || !closed.isEmpty || !group.roles.requests.isEmpty {
                VStack(spacing: Space.s3) {
                    ForEach(channels) { channel in
                        channelRow(channel)
                        if channel.id != channels.last?.id || !closed.isEmpty || !group.roles.requests.isEmpty { Divider() }
                    }
                    // A role's request says where it is, on the channel itself.
                    ForEach(group.roles.requests) { request in
                        HStack(spacing: Space.s2) {
                            lockedRow(request.name, detail: "Waits for @\(group.owner ?? "the owner")’s phone", systemImage: "clock")
                            if model.canCancel(request, in: group) {
                                Button { Task { await model.cancelChannelRequest(request, in: group) } } label: {
                                    Image(systemName: "xmark").font(Typeface.body).fixedIcon().padding(Space.s2)
                                }
                                .buttonStyle(TextPress())
                                .foregroundStyle(theme.textSecondary.color)
                                .accessibilityLabel("Don’t add #\(request.name)")
                            }
                        }
                        if request.id != group.roles.requests.last?.id || !closed.isEmpty { Divider() }
                    }
                    // Everyone sees every channel's name, whether or not their role opens it (owner, 2026-12-23).
                    ForEach(closed) { channel in
                        if model.isSettled(channel, in: group) {
                            lockedRow(channel.name, detail: "No access", systemImage: "lock")
                        } else {
                            lockedRow(channel.name, detail: "Changing to no access", systemImage: "clock")
                        }
                        if channel.id != closed.last?.id { Divider() }
                    }
                }
                .itemCard()
            }
            earlierCard(channels)
        }
    }

    /// The chats from before the group changed hands, one card under today's channels.
    @ViewBuilder private func earlierCard(_ channels: [GroupChannel]) -> some View {
        let older = channels.compactMap { channel in model.earlierRoom(of: channel, in: group).map { (channel, $0) } }
        if !older.isEmpty {
            SectionLabel("Earlier")
            Menu {
                ForEach(older, id: \.1) { channel, room in
                    Button("#\(channel.name)") { model.openChannel?(room, "Earlier in #\(channel.name)") }
                }
            } label: {
                HStack(spacing: Space.s3) {
                    Image(systemName: "clock").font(Typeface.body).fixedIcon().accessibilityHidden(true)
                    Text("Earlier messages").font(Typeface.headline)
                    Spacer(minLength: Space.s2)
                    Image(systemName: "chevron.right").font(Typeface.caption).fixedIcon().accessibilityHidden(true)
                }
                .foregroundStyle(Theme.current.textPrimary.color)
                .itemCard()
            } primaryAction: {
                if older.count == 1 { model.openChannel?(older[0].1, "Earlier in #\(older[0].0.name)") }
            }
        }
    }

    private func channelRow(_ channel: GroupChannel) -> some View {
        let theme = Theme.current
        let count = model.shownUnread(channel, in: group)
        let earlier = model.earlierRoom(of: channel, in: group)
        let actions = Self.channelActions(hasEarlier: earlier != nil, canMute: model.muting != nil, canRename: model.canRenameChannels(in: group),
                                          manages: ownRole?.manages == true, owner: ownRole == .owner)
        return Button { model.openChannel?(channel.room, "#\(channel.name)") } label: {
            HStack(spacing: Space.s3) {
                Image(systemName: "number")
                    .font(Typeface.body).fixedIcon()
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(channel.name)
                        .font(Typeface.headline)
                        .foregroundStyle(theme.textPrimary.color)
                    if let line = model.channelPreview?(channel.room), !model.isSaved(group) {
                        Text(line)
                            .font(count > 0 ? Typeface.caption.weight(.semibold) : Typeface.caption)
                            .foregroundStyle(count > 0 ? theme.textPrimary.color : theme.textSecondary.color)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: Space.s2)
                if !model.canPost(in: channel, of: group), !model.isSaved(group) {
                    if model.isSettled(channel, in: group) { tag("Read only", systemImage: "eye") }
                    else { tag("Changing to read only", systemImage: "clock") }
                }
                if model.groupMuted(group) || model.channelMuted(channel) {
                    Image(systemName: "bell.slash").font(Typeface.caption).fixedIcon()
                        .foregroundStyle(theme.textSecondary.color)
                }
                if count > 0 {
                    Text(count > 99 ? "99+" : "\(count)")
                        .font(Typeface.micro)
                        .fixedIcon()
                        .foregroundStyle(theme.accentOn.color)
                        .padding(.horizontal, Space.s2)
                        .padding(.vertical, Space.s1)
                        .background(Capsule().fill(theme.accent.color))
                } else {
                    Image(systemName: "chevron.right").font(Typeface.caption).fixedIcon()
                        .foregroundStyle(theme.textSecondary.color)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, Space.s1)
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .accessibilityLabel(channelLabel(channel))
        .contextMenu {
            ForEach(actions, id: \.self) { action in
                switch action {
                case .earlier:
                    Button("Earlier messages", systemImage: "clock") {
                        if let earlier { model.openChannel?(earlier, "Earlier in #\(channel.name)") }
                    }
                case .mute:
                    let muted = model.groupMuted(group) || model.channelMuted(channel)
                    Button(muted ? "Unmute" : "Mute", systemImage: muted ? "bell" : "bell.slash") {
                        Task { await model.muteChannel(channel, in: group, muted: !muted) }
                    }
                    .disabled(model.groupMuted(group) || model.updatingMutes)
                case .rename: Button("Rename", systemImage: "square.and.pencil") { editingChannel = channel }
                case .whoCanSee: Button("Who can see it", systemImage: "eye") { editingChannel = channel }
                // Read only is set for each role, on the Roles page.
                case .readOnly: Button("Read only", systemImage: "lock") { showingRoles = true }
                case .delete:
                    Button("Delete", systemImage: "trash", role: .destructive) { deletingChannel = channel }
                        .disabled(model.isWorking)
                }
            }
        }
    }

    enum ChannelAction: Hashable { case earlier, mute, rename, whoCanSee, readOnly, delete }

    /// What holding a channel offers this person.
    static func channelActions(hasEarlier: Bool = false, canMute: Bool, canRename: Bool, manages: Bool,
                               owner: Bool) -> [ChannelAction] {
        var actions: [ChannelAction] = hasEarlier ? [.earlier] : []
        if canMute { actions.append(.mute) }
        if canRename { actions += [.rename, .whoCanSee] }
        if manages { actions.append(.readOnly) }
        if owner { actions.append(.delete) }
        return actions
    }

    private func lockedRow(_ name: String, detail: String, systemImage: String) -> some View {
        HStack(spacing: Space.s3) {
            Image(systemName: systemImage).font(Typeface.body).fixedIcon().accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(name).font(Typeface.headline)
                Text(detail).font(Typeface.caption)
            }
            Spacer(minLength: Space.s2)
        }
        .foregroundStyle(Theme.current.textSecondary.color)
        .accessibilityElement(children: .combine)
    }

    private func tag(_ words: String, systemImage: String) -> some View {
        Label(words, systemImage: systemImage)
            .font(Typeface.caption)
            .foregroundStyle(Theme.current.textSecondary.color)
    }

    private func channelLabel(_ channel: GroupChannel) -> String {
        let count = model.shownUnread(channel, in: group)
        return (count > 0 ? "#\(channel.name), \(count) unread" : "#\(channel.name)")
            + (model.canPost(in: channel, of: group) || model.isSaved(group) ? "" : model.isSettled(channel, in: group) ? ", read only" : ", changing to read only")
    }
}

private struct GroupDocsRouting: ViewModifier {
    let model: GroupsModel
    let group: Group
    let isFullPage: Bool
    @Binding var path: [String]
    @Binding var chosen: Set<String>?
    let showDocs: () -> Void
    let addChannel: () -> Void
    /// What was picked in the Add sheet, done once it has closed.
    @State private var picked: GroupAddChoice?
    @State private var afterAdd: (() -> Void)?

    private var isAdding: Binding<Bool> {
        Binding(get: { model.addingTo == group.room }, set: { if !$0 { model.addingTo = nil } })
    }

    func body(content: Content) -> some View {
        content
            .preference(key: HidesHomeGroupBar.self, value: isFullPage)
            #if DEBUG
            .onAppear { if model.debugDocs { showDocs() } }
            #endif
            .onChange(of: group.room) { path = []; chosen = nil }
            .onChange(of: model.openingDoc, initial: true) { _, room in
                // Activity and a private link open a doc from wherever this group was.
                guard let room, group.docs.contains(where: { $0.room == room }) else { return }
                showDocs()
            }
            .onChange(of: model.addRequest, initial: true) { _, request in
                if request != nil { showDocs() }
            }
            .sheet(isPresented: isAdding, onDismiss: finishAdding) {
                GroupAddSheet(model: model, group: group) { choice in
                    picked = choice
                    model.addingTo = nil
                } other: { action in
                    afterAdd = action
                    model.addingTo = nil
                }
            }
    }

    private func finishAdding() {
        afterAdd?()
        afterAdd = nil
        switch picked {
        case .channel: addChannel()
        case .event: model.eventDraft = (group.room, "")
        case let choice?: model.addRequest = choice
        case nil: break
        }
        picked = nil
    }
}
