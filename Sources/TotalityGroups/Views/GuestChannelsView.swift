import SwiftUI
import TotalityCore
import TotalityUI

/// A Guest's channels (mockup "Guest access and removal"): admins and the owner choose which channels a Guest
/// reads and posts in. Changes save together; a channel that didn't change is named until it's checked.
struct GuestChannelsView: View {
    let model: GroupsModel
    let group: Group
    let member: GroupMember
    let onDone: () -> Void

    private enum Phase: Equatable { case loading, ready, failed, saving }
    @State private var phase: Phase = .loading
    @State private var saved: Set<String> = []
    @State private var allowed: Set<String> = []
    @State private var result = GroupsModel.GuestChannelResult()

    private var current: Group { model.group(group.room) ?? group }
    private var choices: [GroupChannel] { model.guestChannelChoices(in: current) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    header
                    switch phase {
                    case .loading:
                        StateBanner("Checking channels…", systemImage: "clock")
                    case .failed:
                        ProblemCard("Couldn't load channels.", systemImage: "exclamationmark.triangle", detail: "Check your connection.") {
                            HeaderPill("Try again") { Task { await load() } }
                        }
                    case .ready, .saving:
                        content
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop().ignoresSafeArea())
            .navigationTitle("Member detail")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: onDone) } }
        }
        .task { await load() }
    }

    private var header: some View {
        let theme = Theme.current
        return HStack(spacing: Space.s3) {
            PersonFace(photo: nil, name: member.username, diameter: Metric.headerButton)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text("@\(member.username)")
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
                Text(GroupRole.guest.name)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
        .itemCard()
    }

    @ViewBuilder private var content: some View {
        let theme = Theme.current
        if !result.stillIn.isEmpty {
            ProblemCard("Still in " + result.stillIn.map { "#\($0)" }.joined(separator: ", "), systemImage: "number",
                        detail: "@\(member.username) may still receive new messages here.") {
                HeaderPill("Try again") { Task { await save() } }
            }
        }
        if !result.notAdded.isEmpty {
            ProblemCard("Not added to " + result.notAdded.map { "#\($0)" }.joined(separator: ", "), systemImage: "number",
                        detail: "Check your connection.") {
                HeaderPill("Try again") { Task { await save() } }
            }
        }
        if allowed.isEmpty {
            EmptyCard("No channels allowed", systemImage: "number")
        }
        Text("Allowed channels")
            .font(Typeface.caption)
            .foregroundStyle(theme.textSecondary.color)
            .padding(.horizontal, Space.s1)
        VStack(spacing: Space.s2) {
            ForEach(choices) { channel in
                Toggle(isOn: Binding(get: { allowed.contains(channel.room) }, set: { on in
                    if on { allowed.insert(channel.room) } else { allowed.remove(channel.room) }
                })) {
                    Label("#\(channel.name)", systemImage: "number")
                        .font(Typeface.body)
                        .foregroundStyle(theme.textPrimary.color)
                }
                .toggleStyle(GlassToggleStyle())
                .itemCard()
            }
        }
        .disabled(phase == .saving)
        HeaderPill(phase == .saving ? "Saving…" : "Save changes", isProminent: true) { Task { await save() } }
            .disabled(phase == .saving || (allowed == saved && result.isDone))
    }

    private func load() async {
        phase = .loading
        do {
            saved = try await model.guestChannels(of: member, in: current)
            allowed = saved
            phase = .ready
        } catch {
            phase = .failed
        }
    }

    private func save() async {
        phase = .saving
        model.notice = nil
        guard let outcome = await model.setGuestChannels(allowed, for: member, in: current) else {
            phase = .ready
            if model.notice != nil { onDone() }
            return
        }
        result = outcome
        if outcome.isDone { onDone(); return }
        // What took is read back from the rooms, so later edits compare against where they really are.
        if let now = try? await model.guestChannels(of: member, in: current) { saved = now }
        phase = .ready
    }
}
