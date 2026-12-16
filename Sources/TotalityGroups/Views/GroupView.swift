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
    @State private var addingChannel = false
    @State private var newChannel = ""
    @State private var confirmingLeave = false

    enum Sheet: String, Identifiable {
        case members, settings, ownerLeave
        var id: String { rawValue }
    }

    public init(model: GroupsModel, group: Group) {
        self.model = model
        self.group = group
    }

    private var ownRole: GroupRole? { model.ownRole(in: group) }

    public var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s4) {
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
                HeaderMenu("More for \(group.name)", systemImage: "ellipsis") {
                    Button("Members", systemImage: "person.2") { sheet = .members }
                    if ownRole?.manages == true {
                        Button("Settings", systemImage: "gearshape") { sheet = .settings }
                    }
                    Button("Leave \(group.name)", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                        if ownRole == .owner { sheet = .ownerLeave }
                        else { confirmingLeave = true }
                    }
                }
            }
            .padding(.horizontal, Space.s1)

            HStack(spacing: Space.s5) {
                ForEach(["Chat", "Forum", "Calendar", "Wiki"], id: \.self) { tab in
                    let selected = tab == (model.showingForum == group.room ? "Forum" : calendarRoom == group.room ? "Calendar" : wikiRoom == group.room ? "Wiki" : "Chat")
                    Button(tab) {
                        model.showingForum = tab == "Forum" ? group.room : nil
                        wikiRoom = tab == "Wiki" ? group.room : nil
                        calendarRoom = tab == "Calendar" ? group.room : nil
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
            } else {
                channelList
            }
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .ownerLeave:
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.s4) {
                        Text("You own \(group.name)")
                            .font(Typeface.screenTitle)
                            .foregroundStyle(theme.textPrimary.color)
                            .accessibilityAddTraits(.isHeader)
                        EmptyCard("Owners can't leave yet.", systemImage: "person.badge.key")
                        Button {} label: {
                            VStack(alignment: .leading, spacing: Space.s1) {
                                Text("Choose a new owner").font(Typeface.callout)
                                Text("Coming with Delete group").font(Typeface.caption)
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
            }
        }
        .alert("New channel", isPresented: $addingChannel) {
            TextField("Name", text: $newChannel)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
            Button("Add") {
                let name = newChannel
                newChannel = ""
                Task { await model.addChannel(name, to: group) }
            }
            Button("Cancel", role: .cancel) { newChannel = "" }
        } message: {
            Text("Everyone in \(group.name) except guests is added to it.")
        }
        .confirmationDialog("Leave \(group.name)?", isPresented: $confirmingLeave, titleVisibility: .visible) {
            Button("Leave", role: .destructive) { Task { await model.leave(group) } }
        } message: {
            Text("You'll stop getting its messages. What you wrote stays. To come back, someone will need to invite you again.")
        }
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
                    .itemCard()
                }
                .buttonStyle(SoftPress())
                .accessibilityLabel(channelLabel(channel))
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
