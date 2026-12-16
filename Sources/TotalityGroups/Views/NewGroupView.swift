import SwiftUI
import TotalityCore
import TotalityUI

/// Making a group (mockup screen 13): a name and a template. Status sharing comes with presence, later. The label says
/// exactly what's encrypted and what the server still sees.
struct NewGroupView: View {
    let model: GroupsModel
    /// The new group's room, or nil if it was cancelled or failed.
    let onDone: (String?) -> Void
    @State private var name = ""
    @State private var template: GroupTemplate = .workplace

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    TextField("", text: $name, prompt: placeholder("Group name"))
                        .font(Typeface.headline)
                        .raisedField()
                    Text("Start with")
                        .font(Typeface.tileLabel)
                        .tracking(Typeface.tileLabelTracking)
                        .foregroundStyle(theme.textSecondary.color)
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: Space.s3), GridItem(.flexible(), spacing: Space.s3)], spacing: Space.s3) {
                        ForEach(GroupTemplate.allCases) { option in
                            Button { template = option } label: {
                                VStack(alignment: .leading, spacing: Space.s1) {
                                    Text(option.name)
                                        .font(Typeface.callout)
                                        .foregroundStyle(template == option ? theme.accentOn.color : theme.textPrimary.color)
                                    Text(option.summary)
                                        .font(Typeface.caption)
                                        .foregroundStyle(template == option ? theme.accentOn.color : theme.textSecondary.color)
                                }
                                .padding(Space.s4)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background {
                                    if template == option {
                                        RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(theme.accent.color)
                                    }
                                }
                                .neumorphic(template == option ? .flat : .raised, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                            }
                            .buttonStyle(SoftPress())
                            .accessibilityAddTraits(template == option ? .isSelected : [])
                        }
                    }
                    Label {
                        Text("The group's name, its channels' names and every message are end-to-end encrypted. The server sees who's in it and when things are sent.")
                    } icon: {
                        Image(systemName: "lock")
                    }
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    Text("Only you can invite people at first. You can make others admins.")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                    if let notice = model.notice {
                        StateBanner(notice, systemImage: "exclamationmark.circle")
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop().ignoresSafeArea())
            .navigationTitle("New group")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { onDone(nil) } }
                ToolbarItem(placement: .confirmationAction) {
                    if model.isWorking {
                        ProgressView().accessibilityLabel("Making the group")
                    } else {
                        Button("Make") {
                            Task {
                                model.notice = nil
                                if let room = await model.create(name: name, template: template, showStatus: false) { onDone(room) }
                            }
                        }
                        .disabled(GroupNames.group(name) == nil)
                    }
                }
            }
            .interactiveDismissDisabled(model.isWorking)
        }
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
