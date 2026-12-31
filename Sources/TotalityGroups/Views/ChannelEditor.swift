import SwiftUI
import TotalityCore
import TotalityUI

struct ChannelEditor: View {
    @Environment(\.peopleFaces) private var faces
    let model: GroupsModel
    let group: Group
    let channel: GroupChannel?
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var confirmingDelete = false
    @State private var deleting = false
    @State private var saving = false
    @State private var selected = Set<String>()
    @State private var original = Set<String>()
    @State private var loaded = false
    @State private var failure: String?
    @State private var roleAccess: [UUID: RoleChannelAccess] = [:]

    init(model: GroupsModel, group: Group, channel: GroupChannel? = nil) {
        self.model = model
        self.group = group
        self.channel = channel
        _name = State(initialValue: channel?.name ?? "")
    }

    private var canEdit: Bool { channel == nil ? model.canAddChannels(in: group) : model.canRenameChannels(in: group) }
    private var manages: Bool { model.ownRole(in: group)?.manages == true }
    private var roles: [GroupCustomRole] { (model.group(group.room) ?? group).roles.list }

    private var guests: [GroupMember] {
        // Only the owner's phone makes the room, so only there can Guests be added while it's made.
        guard manages, channel != nil || model.ownRole(in: group) == .owner else { return [] }
        return (model.group(group.room) ?? group).members.filter { $0.role == .guest && !$0.isInvited }
    }

    static func deleteTitle(owner: Bool, retired: Bool) -> String {
        guard owner else { return "Only the owner can delete this channel." }
        return retired ? "Try again" : "Delete channel"
    }

    static func confirmation(_ name: String) -> String {
        "Delete #\(name)? Everyone loses access to this channel. This can't be undone."
    }

    private var retired: Bool {
        guard let channel else { return false }
        return model.group(group.room)?.retired.contains(channel) == true
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    if let channel, !retired, model.muting != nil {
                        Toggle("Mute channel", isOn: Binding(
                            get: { model.groupMuted(group) || model.channelMuted(channel) },
                            set: { on in Task { await model.muteChannel(channel, in: group, muted: on) } }
                        ))
                        .tint(Theme.current.accent.color)
                        .disabled(model.groupMuted(group) || model.updatingMutes)
                        .itemCard()
                        // The group's own mute silences mentions too, so the rule is only shown without it.
                        if !model.groupMuted(group) {
                            Text("A direct @ still gets through a muted channel.")
                                .font(Typeface.caption)
                                .foregroundStyle(Theme.current.textSecondary.color)
                        }
                    }
                    if let channel, channel.kind == .text, let earlier = model.earlierRoom(of: channel, in: group) {
                        HeaderPill("Earlier messages", systemImage: "clock", expands: true) {
                            dismiss()
                            model.openChannel?(earlier, "Earlier in #\(channel.name)")
                        }
                    }
                    if canEdit && !retired {
                        SectionLabel("Channel name")
                        HStack(spacing: Space.s2) {
                            Image(systemName: "number").accessibilityHidden(true)
                            TextField("Channel name", text: $name, prompt: .prompt("Channel name"))
                                .autocorrectionDisabled()
                                #if os(iOS)
                                .textInputAutocapitalization(.never)
                                #endif
                                .onChange(of: name) { if loaded { failure = nil } }
                        }
                        .raisedField()
                        if channel == nil, manages, !roles.isEmpty {
                            VStack(alignment: .leading, spacing: Space.s1) {
                                SectionLabel("Roles")
                                ForEach(roles) { role in
                                    RoleMenuRow(title: role.name, image: "person.2", options: RoleChannelAccess.allCases, selection: Binding(
                                        get: { roleAccess[role.id] ?? role.channels }, set: { roleAccess[role.id] = $0 }
                                    ), isDifferent: (roleAccess[role.id] ?? role.channels) != role.channels, label: \.name)
                                }
                            }
                            .itemCard()
                        }
                        if !guests.isEmpty && (channel == nil || channel?.kind == .text) {
                            SectionLabel("Guests")
                            if !loaded && failure == nil { ProgressView() }
                            ForEach(loaded ? guests : []) { guest in
                                let handle = guest.username.lowercased()
                                Toggle(personName(guest.username, faces), isOn: Binding(get: { selected.contains(handle) }, set: { on in
                                    if on { selected.insert(handle) } else { selected.remove(handle) }
                                }))
                                .toggleStyle(GlassToggleStyle())
                                .itemCard()
                            }
                        }
                    }
                    if let failure { StateBanner(failure, systemImage: "exclamationmark.circle") }
                    if deleting {
                        ProgressView("Deleting channel…")
                    } else if saving {
                        ProgressView(channel == nil ? "Creating channel…" : "Saving changes…")
                    } else if channel == nil {
                        HeaderPill("Create channel", isProminent: true, expands: true, action: save)
                            .disabled(model.isWorking)
                    } else if let channel, manages, channel.kind == .text {
                        let owner = model.ownRole(in: model.group(group.room) ?? group) == .owner
                        SwiftUI.Group {
                            if owner {
                                HeaderPill(Self.deleteTitle(owner: true, retired: retired), systemImage: retired ? "arrow.clockwise" : "trash", expands: true, isDestructive: true) {
                                    if retired { delete(channel) } else { confirmingDelete = true }
                                }
                                .disabled(model.isWorking)
                            } else {
                                Text(Self.deleteTitle(owner: false, retired: retired))
                                    .font(Typeface.caption)
                                    .foregroundStyle(Theme.current.textSecondary.color)
                            }
                        }
                        .confirmationDialog(Self.confirmation(channel.name), isPresented: $confirmingDelete, titleVisibility: .visible) {
                            Button("Delete channel", role: .destructive) { delete(channel) }
                            Button("Cancel", role: .cancel) {}
                        }
                    }
                }
                .font(Typeface.body)
                .foregroundStyle(Theme.current.textPrimary.color)
                .padding(Space.s4)
                .disabled(saving || deleting)
            }
            .background(Backdrop().ignoresSafeArea())
            .sheetHeader(channel.map { "#\($0.name)" } ?? "New channel", close: canEdit ? "Cancel" : "Done", isCloseDisabled: saving || deleting, onClose: { dismiss() }) {
                if let channel, canEdit, !retired {
                    HeaderPill("Save", isProminent: true, action: save)
                        .disabled(saving || deleting || model.isWorking || (GroupNames.channel(name) == channel.name && original == selected))
                }
            }
        }
        .task {
            if let channel, canEdit, !retired, channel.kind == .text, !guests.isEmpty {
                do {
                    let members = try await model.rooms.freshMembers(of: channel.room)
                    original = Set(members.map { $0.username.lowercased() })
                    selected = original
                } catch {
                    failure = "Couldn’t check guest access."
                    return
                }
            }
            loaded = true
        }
        .interactiveDismissDisabled(saving || deleting)
    }

    private func delete(_ channel: GroupChannel) {
        deleting = true
        failure = nil
        Task {
            let done = await model.deleteChannel(channel, in: group)
            deleting = false
            if done { dismiss() }
            else {
                failure = model.notice ?? "Couldn’t delete the channel."
                model.notice = nil
            }
        }
    }

    private func save() {
        guard !saving else { return }
        saving = true
        failure = nil
        model.notice = nil
        Task {
            var saved = true
            if let channel {
                for guest in guests {
                    let handle = guest.username.lowercased()
                    guard original.contains(handle) != selected.contains(handle) else { continue }
                    let allowed: Set<String> = selected.contains(handle) ? [channel.room] : []
                    guard await model.setGuestChannels(allowed, for: guest, in: group, only: channel.room)?.isDone == true else {
                        saved = false
                        break
                    }
                    if allowed.isEmpty { original.remove(handle) } else { original.insert(handle) }
                }
                if saved && GroupNames.channel(name) != channel.name {
                    saved = await model.renameChannel(channel, to: name, in: group)
                }
            } else {
                saved = model.ownRole(in: group) == .owner
                    ? await model.addChannel(name, to: group, guests: selected, roleAccess: roleAccess)
                    : await model.requestChannel(name, access: roleAccess, in: group)
            }
            saving = false
            if saved { dismiss() }
            else {
                failure = model.notice ?? "Couldn’t save the channel. Try again."
                model.notice = nil
            }
        }
    }
}
