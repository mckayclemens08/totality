import SwiftUI
import TotalityCore
import TotalityUI

struct NewGroupView: View {
    let model: GroupsModel
    let onDone: (String?) -> Void
    @State private var name = ""
    @State private var template: GroupTemplate = .workplace
    @State private var created: String?
    @State private var inviting = false
    @State private var failed = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    if let progress = model.creationProgress {
                        VStack(alignment: .leading, spacing: Space.s3) {
                            Text(name).font(Typeface.headline)
                            ProgressView(value: Double(progress.completed), total: Double(progress.total)) {
                                Text(progress.stage).font(Typeface.body)
                            }
                            .tint(Theme.current.accent.color)
                        }
                        .itemCard()
                    } else if let created {
                        EmptyCard(model.group(created)?.name ?? name, systemImage: "checkmark.circle")
                        contents
                        HeaderPill("Invite people now", isProminent: true, expands: true) { inviting = true }
                            .disabled(model.group(created) == nil)
                        HeaderPill("Open group", expands: true) { onDone(created) }
                    } else {
                        preview
                    }
                }
                .foregroundStyle(Theme.current.textPrimary.color)
                .padding(Space.s4)
            }
            .background(Backdrop().ignoresSafeArea())
            .navigationTitle(created != nil ? "Group created" : model.creationProgress != nil ? "New group" : "Preview group")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(created != nil || model.pendingSetup?.room != nil ? "Done" : "Cancel") {
                        model.discardSetup()
                        onDone(nil)
                    }
                    .disabled(model.isWorking)
                }
            }
            .sheet(isPresented: $inviting) {
                if let created, let group = model.group(created) {
                    GroupMembersView(model: model, group: group) { inviting = false }
                }
            }
        }
        .interactiveDismissDisabled(model.isWorking || model.pendingSetup != nil)
    }

    @ViewBuilder private var preview: some View {
        SwiftUI.Group {
            TextField("", text: $name, prompt: placeholder("Group name"))
                .font(Typeface.headline)
                .raisedField()
                .accessibilityLabel("Group name")
            Text("Template").font(Typeface.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: Space.s8 * 2), spacing: Space.s2)], spacing: Space.s2) {
                ForEach(GroupTemplate.allCases) { option in
                    FilterPill(option.name, isSelected: template == option) { template = option }
                }
            }
        }
        .disabled(model.pendingSetup?.room != nil || model.isWorking)
        contents
        Label("The group’s name, its channels’ names and every message are end-to-end encrypted. The server sees who’s in it and when things are sent.", systemImage: "lock")
            .font(Typeface.body)
            .foregroundStyle(Theme.current.textSecondary.color)
        if failed {
            StateBanner(model.notice ?? "Couldn’t create the group.", systemImage: "exclamationmark.circle")
        }
        HeaderPill(failed ? "Retry" : "Create group", isProminent: true, expands: true) {
            Task {
                let room: String?
                if model.pendingSetup?.room != nil {
                    room = await model.retryCreation()
                } else {
                    room = await model.create(name: name, template: template, showStatus: false)
                }
                failed = room == nil || model.pendingSetup != nil
                if !failed { created = room }
            }
        }
        .disabled(model.isWorking || GroupNames.group(name) == nil)
    }

    private var contents: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            Text("Channels").font(Typeface.headline)
            ForEach(template.channels, id: \.self) { channel in
                Label(channel, systemImage: "number")
            }
            Divider()
            Text("Tabs").font(Typeface.headline)
            Label("Chat", systemImage: "bubble.left.and.bubble.right")
            Label("Forum", systemImage: "text.bubble")
            Label("Calendar", systemImage: "calendar")
            Label("Wiki", systemImage: "book")
        }
        .font(Typeface.body)
        .frame(maxWidth: .infinity, alignment: .leading)
        .itemCard()
    }
}

/// Renaming a group. Admins and the owner only.
struct GroupSettingsView: View {
    let model: GroupsModel
    let group: Group
    let onDone: () -> Void
    @State private var name: String
    @State private var adminTags: Bool

    init(model: GroupsModel, group: Group, onDone: @escaping () -> Void) {
        self.model = model
        self.group = group
        self.onDone = onDone
        _name = State(initialValue: group.name)
        _adminTags = State(initialValue: group.adminTags)
    }

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    TextField("", text: $name, prompt: placeholder("Group name"))
                        .font(Typeface.headline)
                        .raisedField()
                    Toggle("Only admins make tags", isOn: $adminTags).font(Typeface.body).itemCard()
                    Text("Started as \(group.template.name).")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                    if let notice = model.notice {
                        StateBanner(notice, systemImage: "exclamationmark.circle")
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop().ignoresSafeArea())
            .navigationTitle("Settings")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: onDone) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task { if await model.update(group, name: name, showStatus: group.showStatus, adminTags: adminTags) { onDone() } }
                    }
                    .disabled(model.isWorking || GroupNames.group(name) == nil)
                }
            }
        }
    }
}
