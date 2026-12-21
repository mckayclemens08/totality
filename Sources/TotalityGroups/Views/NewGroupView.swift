import SwiftUI
import TotalityCore
import TotalityUI

struct NewGroupView: View {
    let model: GroupsModel
    let onDone: (String?) -> Void
    @State private var draftName = ""
    @State private var draftTemplate: GroupTemplate = .workplace
    private var pending: GroupsModel.Setup? { created == nil ? model.pendingSetup : nil }
    var name: String { pending?.name ?? draftName }
    var template: GroupTemplate { pending?.template ?? draftTemplate }
    var retrying: Bool { failed || pending != nil }
    var canSubmit: Bool { !model.isWorking && (pending != nil || GroupNames.group(name) != nil) }
    @State private var created: String?
    @State private var inviting = false
    @State private var failed = false

    func dismissSheet() { onDone(nil) }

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
                    Button(created != nil || pending != nil ? "Done" : "Cancel", action: dismissSheet)
                        .disabled(model.isWorking)
                }
            }
            .sheet(isPresented: $inviting) {
                if let created, let group = model.group(created) {
                    GroupMembersView(model: model, group: group) { inviting = false }
                }
            }
        }
        .interactiveDismissDisabled(model.isWorking)
    }

    @ViewBuilder private var preview: some View {
        SwiftUI.Group {
            TextField("", text: Binding(get: { name }, set: { draftName = $0 }), prompt: placeholder("Group name"))
                .font(Typeface.headline)
                .raisedField()
                .accessibilityLabel("Group name")
            Text("Template").font(Typeface.headline)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Space.s2) {
                ForEach(GroupTemplate.allCases) { option in
                    FilterPill(option.name, isSelected: template == option) { draftTemplate = option }
                }
                }
            }
            .scrollClipDisabled()
        }
        .disabled(pending != nil || model.isWorking)
        contents
        Label("The group’s name, its channels’ names and every message are end-to-end encrypted. The server sees who’s in it and when things are sent.", systemImage: "lock")
            .font(Typeface.body)
            .foregroundStyle(Theme.current.textSecondary.color)
        if retrying {
            StateBanner(model.notice ?? "Couldn’t create the group.", systemImage: "exclamationmark.circle")
        }
        HeaderPill(retrying ? "Retry" : "Create group", isProminent: true, expands: true) {
            Task {
                let room: String?
                draftName = name
                draftTemplate = template
                if let id = pending?.room {
                    room = await model.retryCreation(in: id)
                } else {
                    room = await model.create(name: name, template: template, showStatus: false)
                }
                failed = room.map { model.setups[$0] != nil } ?? true
                if !failed { created = room }
            }
        }
        .disabled(!canSubmit)
    }

    private var contents: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            Text("Channels").font(Typeface.headline)
            ForEach(template.channels, id: \.self) { channel in
                HStack(spacing: Space.s2) {
                    Image(systemName: "number").frame(width: Space.s6)
                    Text(channel)
                }
            }
            Divider()
            Text("Tabs").font(Typeface.headline)
            ForEach([("Chat", "bubble.left.and.bubble.right"), ("Forum", "text.bubble"), ("Calendar", "calendar"),
                     ("Wiki", "book")], id: \.0) { name, icon in
                HStack(spacing: Space.s2) {
                    Image(systemName: icon).frame(width: Space.s6)
                    Text(name)
                }
            }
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
    @State private var isPublic: Bool
    @State private var summary: String

    init(model: GroupsModel, group: Group, onDone: @escaping () -> Void) {
        self.model = model
        self.group = group
        self.onDone = onDone
        _name = State(initialValue: group.name)
        _adminTags = State(initialValue: group.adminTags)
        _isPublic = State(initialValue: group.isPublic)
        _summary = State(initialValue: group.summary)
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
                    VStack(alignment: .leading, spacing: Space.s2) {
                        Toggle("Public", isOn: $isPublic).font(Typeface.body)
                        Text("Public content is not encrypted. Only the name, picture, description, and member count become public. Channels, docs, and members stay private unless marked public separately.")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                        if isPublic {
                            TextField("", text: $summary, prompt: placeholder("Description"), axis: .vertical)
                                .font(Typeface.body)
                                .lineLimit(2...4)
                                .raisedField()
                        }
                    }
                    .itemCard()
                    if model.ownRole(in: group)?.manages == true {
                        NavigationLink {
                            GroupInviteLinksView(model: model, group: group)
                        } label: {
                            HStack {
                                Text("Invite links")
                                    .font(Typeface.body)
                                    .foregroundStyle(theme.textPrimary.color)
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right")
                                    .font(Typeface.caption.weight(.semibold))
                                    .foregroundStyle(theme.textSecondary.color)
                            }
                            .itemCard()
                        }
                        .buttonStyle(SoftPress())
                    }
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
                        Task {
                            if await model.update(
                                group, name: name, showStatus: group.showStatus,
                                adminTags: adminTags, isPublic: isPublic, summary: summary
                            ) { onDone() }
                        }
                    }
                    .disabled(model.isWorking || GroupNames.group(name) == nil)
                }
            }
        }
    }
}
