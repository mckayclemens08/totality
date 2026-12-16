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

    public init(model: GroupsModel, selected: Binding<String?>) {
        self.model = model
        _selected = selected
    }

    public var body: some View {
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
                HeaderPill("New group", systemImage: "plus", iconOnly: true) { making = true }
            }
            .padding(Space.s2)
        }
        .scrollClipDisabled()
        .sheet(isPresented: $making) {
            NewGroupView(model: model) { room in
                making = false
                if let room { choose(room) }
            }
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
                    if model.invites.isEmpty {
                        EmptyCard("No invites", systemImage: "person.3", detail: "When someone asks you into a group, it shows here.")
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
