import SwiftUI
import TotalityCore
import TotalityUI

/// A group opened from its pill, in place of Home's tiles.
public struct GroupView: View {
    let model: GroupsModel
    let group: Group
    @State private var sheet: Sheet?
    @State private var wikiRoom: String?
    @State private var calendarRoom: String?
    @State private var docsRoom: String?
    @State private var agentsRoom: String?
    @State private var addingChannel = false
    @State private var editingChannel: GroupChannel?
    @State private var confirmingLeave = false
    @State private var confirmingDelete = false
    @State private var linkOpens: String?

    enum Sheet: String, Identifiable {
        case members, settings, ownerLeave, search, export, deleting
        var id: String { rawValue }
    }

    public init(model: GroupsModel, group: Group) {
        self.model = model
        self.group = group
    }

    private var ownRole: GroupRole? { model.ownRole(in: group) }

    /// Agents comes after Wiki once someone turns on Ask here, or a request waits for this person.
    private var tabs: [String] {
        model.showsAgents(in: group) ? ["Chat", "Forum", "Calendar", "Wiki", "Agents", "Docs"] : ["Chat", "Forum", "Calendar", "Wiki", "Docs"]
    }

    public var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s4) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s3) {
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(group.name)
                        .font(Typeface.display)
                        .foregroundStyle(theme.textPrimary.color)
                        .accessibilityAddTraits(.isHeader)
                    HStack(spacing: Space.s2) {
                        Text(summary)
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                        if group.isPublic {
                            Text("Public")
                                .font(Typeface.micro)
                                .foregroundStyle(theme.textPrimary.color)
                                .padding(.horizontal, Space.s2)
                                .padding(.vertical, Space.s1)
                                .background(Capsule().fill(theme.highlight.color))
                                .accessibilityLabel("Public group")
                        }
                    }
                }
                Spacer(minLength: Space.s2)
                HeaderButton("Search group", systemImage: "magnifyingglass") { sheet = .search }
                HeaderMenu("More for \(group.name)", systemImage: "ellipsis") {
                    if model.muting != nil { GroupMuteButton(model: model, group: group) }
                    Button("Members", systemImage: "person.2") { sheet = .members }
                    if model.agentsAvailable(in: group) {
                        Toggle(isOn: Binding(get: { model.askOn.contains(group.room) }, set: { on in
                            Task { await model.setAskOn(on, in: group) }
                            if on { agentsRoom = group.room; wikiRoom = nil; calendarRoom = nil; docsRoom = nil; model.showingForum = nil }
                        })) {
                            Label("Use Ask in this group", systemImage: "sparkles")
                        }
                    }
                    if ownRole?.manages == true {
                        Button("Settings", systemImage: "gearshape") { sheet = .settings }
                        Button("Export", systemImage: "square.and.arrow.up") { sheet = .export }
                    }
                    if ownRole == .owner {
                        Button("Delete group", systemImage: "trash", role: .destructive) { confirmingDelete = true }
                    }
                    Button("Leave \(group.name)", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                        if ownRole == .owner { sheet = .ownerLeave }
                        else { confirmingLeave = true }
                    }
                }
            }
            .padding(.horizontal, Space.s1)

            HStack(spacing: Space.s5) {
                ForEach(tabs, id: \.self) { tab in
                    let selected = tab == (model.showingForum == group.room ? "Forum" : calendarRoom == group.room ? "Calendar" : wikiRoom == group.room ? "Wiki" : agentsRoom == group.room ? "Agents" : docsRoom == group.room ? "Docs" : "Chat")
                    Button(tab) {
                        model.showingForum = tab == "Forum" ? group.room : nil
                        wikiRoom = tab == "Wiki" ? group.room : nil
                        calendarRoom = tab == "Calendar" ? group.room : nil
                        agentsRoom = tab == "Agents" ? group.room : nil
                        docsRoom = tab == "Docs" ? group.room : nil
                    }
                        .buttonStyle(SoftPress())
                        .font(Typeface.callout)
                        .foregroundStyle(selected ? theme.textPrimary.color : theme.textTertiary.color)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.horizontal, Space.s1)

            if let notice = model.notice {
                StateBanner(notice, systemImage: "exclamationmark.circle")
                    .onTapGesture { model.notice = nil }
            }

            if model.showingForum == group.room {
                ForumView(model: model, group: group).id(group.room)
            } else if calendarRoom == group.room {
                GroupCalendarView(model: model, group: group).id(group.room)
            } else if wikiRoom == group.room {
                WikiView(model: model, group: group).id(group.room)
            } else if agentsRoom == group.room, model.showsAgents(in: group) {
                GroupAgentsView(model: model, group: group).id(group.room)
            } else if docsRoom == group.room {
                GroupDocsView(model: model, group: group).id(group.room)
            } else {
                channelList
            }
        }
        .sheet(item: $sheet, onDismiss: {
            if let linkOpens {
                self.linkOpens = nil
                model.openingDoc = linkOpens
            }
        }) { sheet in
            switch sheet {
            case .search:
                GroupSearchView(model: model, group: group) { room in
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
                        Text("Choose a new owner first. You can leave \(group.name) only after they accept ownership. Leaving never deletes the group.")
                            .font(Typeface.callout)
                            .foregroundStyle(theme.textSecondary.color)
                        Button {} label: {
                            VStack(alignment: .leading, spacing: Space.s1) {
                                Text("Choose a new owner").font(Typeface.callout)
                                Text("Not available yet").font(Typeface.caption)
                            }
                            .foregroundStyle(theme.textTertiary.color)
                            .itemCard()
                        }
                        .buttonStyle(.plain)
                        .disabled(true)
                        HeaderPill("Close", expands: true) { self.sheet = nil }
                    }
                    .padding(Space.s4)
                }
                .background(Backdrop().ignoresSafeArea())
                .presentationDetents([.medium, .large])
            case .members: GroupMembersView(model: model, group: group) { self.sheet = nil }
            case .settings: GroupSettingsView(model: model, group: group) { self.sheet = nil }
            case .export: GroupExportView(model: model, group: group) { self.sheet = nil }
            case .deleting: GroupDeletingView(model: model, group: group) { self.sheet = nil }
            }
        }
        .confirmationDialog("Delete \(group.name)?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete group", role: .destructive) { sheet = .deleting }
        } message: {
            Text("Everyone loses access to the group and its channels. This can't be undone. Saved copies may remain.")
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
        .sheet(isPresented: $addingChannel) {
            ChannelEditor(model: model, group: group)
        }
        .sheet(item: $editingChannel) { channel in
            ChannelEditor(model: model, group: group, channel: channel)
        }
        .confirmationDialog("Leave \(group.name)?", isPresented: $confirmingLeave, titleVisibility: .visible) {
            Button("Leave", role: .destructive) { Task { await model.leave(group) } }
        } message: {
            Text("You'll stop getting its messages. What you wrote stays. To come back, someone will need to invite you again.")
        }
    }

    private func showDocument(_ room: String) {
        model.showingForum = nil
        wikiRoom = nil
        calendarRoom = nil
        agentsRoom = nil
        docsRoom = group.room
        linkOpens = room
    }

    private var summary: String {
        let people = group.members.filter { !$0.isInvited }.count
        let label = people == 1 ? "1 member" : "\(people) members"
        return [label, ownRole?.name].compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder
    private var channelList: some View {
        let theme = Theme.current
        let channels = model.channels(of: group).filter { $0.kind == .text }
        VStack(alignment: .leading, spacing: Space.s2) {
            Text("TEXT")
                .font(Typeface.tileLabel)
                .tracking(Typeface.tileLabelTracking)
                .foregroundStyle(theme.textSecondary.color)
                .padding(.horizontal, Space.s1)
            ForEach(model.pendingDeletions(in: group)) { channel in
                HStack {
                    let remaining = model.unfinishedDeletions[channel.room] ?? []
                    Text(remaining.isEmpty ? "Finish deleting #\(channel.name)" :
                        "Still in #\(channel.name): " + remaining.map { "@\($0)" }.joined(separator: ", "))
                        .font(Typeface.callout)
                    Spacer()
                    Button("Retry") {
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
                if channels.isEmpty {
                    EmptyCard(group.channels.contains { $0.kind == .text } ? "No channels for you yet" : "No channels yet",
                              systemImage: "number")
                }
            }
            ForEach(channels) { channel in
                HStack(spacing: Space.s2) {
                    Button { model.openChannel?(channel.room, "#\(channel.name)") } label: {
                        HStack(spacing: Space.s3) {
                            Image(systemName: "number")
                                .foregroundStyle(theme.textSecondary.color)
                                .accessibilityHidden(true)
                            Text(channel.name)
                                .font(Typeface.body)
                                .foregroundStyle(theme.textPrimary.color)
                            Spacer(minLength: Space.s2)
                            if let count = model.unread[channel.room], count > 0 {
                                Text(count > 99 ? "99+" : "\(count)")
                                    .font(Typeface.micro)
                                    .foregroundStyle(theme.accentOn.color)
                                    .padding(.horizontal, Space.s2)
                                    .padding(.vertical, Space.s1)
                                    .background(Capsule().fill(theme.accent.color))
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(SoftPress())
                    .accessibilityLabel(channelLabel(channel))
                    if ownRole?.manages == true || model.muting != nil {
                        Button { editingChannel = channel } label: {
                            Image(systemName: model.groupMuted(group) || model.channelMuted(channel) ? "bell.slash" : "ellipsis")
                                .padding(Space.s2)
                        }
                        .buttonStyle(SoftPress())
                        .foregroundStyle(theme.textSecondary.color)
                        .accessibilityLabel("Settings for #\(channel.name)")
                    }
                }
                .itemCard()
            }
            if ownRole == .owner {
                HeaderPill("Channel", systemImage: "plus") { addingChannel = true }
                    .disabled(model.isWorking)
            }
        }
    }

    private func channelLabel(_ channel: GroupChannel) -> String {
        let count = model.unread[channel.room] ?? 0
        return count > 0 ? "#\(channel.name), \(count) unread" : "#\(channel.name)"
    }
}
