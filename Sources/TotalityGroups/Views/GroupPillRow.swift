import SwiftUI
import TotalityCore
import TotalityUI

/// The row of pills at the top of Home: Home, each group, invites waiting, then + (mockup screen 1).
/// `selected` is the group shown in place of Home's tiles, or nil for Home.
public struct GroupPillRow: View {
    let model: GroupsModel
    @Binding var selected: String?
    @State private var making = false
    @State private var answering = false
    @State private var explaining: String?

    public init(model: GroupsModel, selected: Binding<String?>) {
        self.model = model
        _selected = selected
    }

    public var body: some View {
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
            if model.groups.isEmpty {
                switch model.phase {
                case .loading:
                    HStack(spacing: Space.s3) {
                        ProgressView()
                        Text("Checking your groups…").font(Typeface.body)
                    }
                    .frame(maxWidth: .infinity)
                    .itemCard()
                case .ready where !model.isIncomplete:
                    if model.invites.isEmpty {
                        EmptyCard("No groups yet", systemImage: "person.3") {
                            HeaderPill("Create a group", isProminent: true) { making = true }
                        }
                    }
                case .ready, .unavailable:
                    EmptyCard("Couldn’t check your groups", systemImage: "wifi.slash") {
                        HeaderPill("Try again") { Task { await model.load() } }
                    }
                }
            }
        }
        .foregroundStyle(Theme.current.textPrimary.color)
        .sheet(isPresented: $making) {
            NewGroupView(model: model) { room in
                making = false
                if let room { choose(room) }
            }
        }
    }

    private var pills: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Space.s2) {
                FilterPill("Home", isSelected: selected == nil) { choose(nil) }
                ForEach(model.groups) { group in
                    FilterPill(pillTitle(group), isSelected: selected == group.room) { choose(group.room) }
                        .accessibilityLabel(accessibilityTitle(group))
                }
                if !model.invites.isEmpty {
                    FilterPill(model.invites.count == 1 ? "1 invite" : "\(model.invites.count) invites", isSelected: false) {
                        answering = true
                    }
                }
                switch model.phase {
                case .unavailable(let reason) where !model.groups.isEmpty:
                    FilterPill("Groups unavailable", isSelected: false) { explaining = reason }
                case .ready where model.isIncomplete && !model.groups.isEmpty:
                    FilterPill("Didn't fully load", isSelected: false) {
                        explaining = "Some groups or channels didn’t load."
                    }
                case .loading, .ready, .unavailable:
                    // Groups appear once Messages has connected; until then the row is Home and +.
                    EmptyView()
                }
                // The same pill as the rest of the row, so they line up (mockup screen 1).
                FilterPill("+", isSelected: false) { making = true }
                    .accessibilityLabel("New group")
            }
            .padding(Space.s2)
        }
        .scrollClipDisabled()
        // Names, channels, unread counts and invites change in rooms Home doesn't watch one by one, so it
        // looks again every half minute while it's showing.
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                if !Task.isCancelled, model.phase != .loading { await model.load() }
            }
        }
        .alert("Groups", isPresented: Binding(get: { explaining != nil }, set: { if !$0 { explaining = nil } })) {
            Button("Try again") { Task { await model.load() } }
            Button("OK", role: .cancel) {}
        } message: {
            Text(explaining ?? "")
        }
        .sheet(isPresented: $answering) {
            GroupInvitesView(model: model) { answering = false }
                .presentationDetents([.medium, .large])
        }
        .onChange(of: model.groups.map(\.room)) { _, rooms in
            // A group you left or were removed from goes back to Home.
            if let selected, !rooms.contains(selected) { choose(nil) }
        }
    }

    private func choose(_ room: String?) {
        withMotion(Motion.smooth) { selected = room }
    }

    private func unread(_ group: Group) -> Int {
        model.channels(of: group).reduce(0) { $0 + (model.unread[$1.room] ?? 0) }
    }

    private func pillTitle(_ group: Group) -> String {
        let count = unread(group)
        return count > 0 ? "\(group.name)  \(min(count, 99))" : group.name
    }

    private func accessibilityTitle(_ group: Group) -> String {
        let count = unread(group)
        return count > 0 ? "\(group.name), \(count) unread" : group.name
    }
}

/// Groups you've been invited to. Their names are encrypted, so until you join, only who asked shows.
struct GroupInvitesView: View {
    let model: GroupsModel
    let onDone: () -> Void

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    Text("A group's name is encrypted, so you'll see it once you join.")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                    if let notice = model.notice {
                        StateBanner(notice, systemImage: "exclamationmark.circle")
                            .onTapGesture { model.notice = nil }
                    }
                    if model.invites.isEmpty {
                        EmptyCard("No invites", systemImage: "person.3")
                    }
                    ForEach(model.invites) { invite in
                        HStack(spacing: Space.s3) {
                            Image(systemName: "person.3")
                                .foregroundStyle(theme.textSecondary.color)
                                .accessibilityHidden(true)
                            Text(invite.inviter.map { "@\($0) invited you to a group" } ?? "You're invited to a group")
                                .font(Typeface.body)
                                .foregroundStyle(theme.textPrimary.color)
                            Spacer(minLength: Space.s2)
                            Button("Decline") { Task { await model.decline(invite) } }
                                .buttonStyle(SoftPress())
                                .foregroundStyle(theme.textSecondary.color)
                            HeaderPill("Join", isProminent: true) { Task { await model.accept(invite) } }
                        }
                        .disabled(model.isWorking)
                        .itemCard()
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop().ignoresSafeArea())
            .navigationTitle("Group invites")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", action: onDone) } }
        }
    }
}
