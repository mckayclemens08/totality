import SwiftUI
import TotalityUI

struct ChannelEditor: View {
    let model: GroupsModel
    let group: Group
    let channel: GroupChannel?
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var saving = false
    @State private var failure: String?

    init(model: GroupsModel, group: Group, channel: GroupChannel? = nil) {
        self.model = model
        self.group = group
        self.channel = channel
        _name = State(initialValue: channel?.name ?? "")
    }

    private var canEdit: Bool { model.ownRole(in: group)?.manages == true }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    Text(channel.map { "#\($0.name)" } ?? group.name).font(Typeface.headline)
                    if let channel, model.muting != nil {
                        Toggle("Mute channel", isOn: Binding(
                            get: { model.groupMuted(group) || model.channelMuted(channel) },
                            set: { on in Task { await model.muteChannel(channel, in: group, muted: on) } }
                        ))
                        .tint(Theme.current.accent.color)
                        .disabled(model.groupMuted(group) || model.updatingMutes)
                        .itemCard()
                    }
                    if canEdit {
                        Text("Channel name").font(Typeface.callout)
                        HStack(spacing: Space.s2) {
                            Image(systemName: "number").accessibilityHidden(true)
                            TextField("Channel name", text: $name)
                                .autocorrectionDisabled()
                                #if os(iOS)
                                .textInputAutocapitalization(.never)
                                #endif
                                .onChange(of: name) { failure = nil }
                        }
                        .raisedField()
                    }
                    if let failure { StateBanner(failure, systemImage: "exclamationmark.circle") }
                    if saving {
                        ProgressView(channel == nil ? "Creating channel…" : "Saving changes…")
                    } else if channel == nil {
                        HeaderPill("Create channel", isProminent: true, expands: true, action: save)
                            .disabled(model.isWorking)
                    }
                }
                .font(Typeface.body)
                .foregroundStyle(Theme.current.textPrimary.color)
                .padding(Space.s4)
                .disabled(saving)
            }
            .background(Backdrop().ignoresSafeArea())
            .navigationTitle(channel == nil ? "New channel" : "Channel settings")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(canEdit ? "Cancel" : "Done") { dismiss() }.disabled(saving)
                }
                if let channel, canEdit {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save", action: save)
                            .disabled(saving || model.isWorking || GroupNames.channel(name) == channel.name)
                    }
                }
            }
        }
        .interactiveDismissDisabled(saving)
    }

    private func save() {
        guard !saving else { return }
        saving = true
        failure = nil
        model.notice = nil
        Task {
            let saved: Bool
            if let channel {
                saved = await model.renameChannel(channel, to: name, in: group)
            } else {
                saved = await model.addChannel(name, to: group)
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
