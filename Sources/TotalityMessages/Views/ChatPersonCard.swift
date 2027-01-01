import SwiftUI
import TotalityCore
import TotalityUI

public enum ChatPersonDestination: Sendable {
    case mail(String), profile(String), contact(String)
}

private struct PersonDestinationKey: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable (ChatPersonDestination) -> Void)? = nil
}

public extension EnvironmentValues {
    var chatPersonDestination: (@MainActor @Sendable (ChatPersonDestination) -> Void)? {
        get { self[PersonDestinationKey.self] }
        set { self[PersonDestinationKey.self] = newValue }
    }
}

struct ChatPersonCard: View {
    let id: String
    let messages: MessagesModel
    let chat: ChatModel
    let onBlocked: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.chatPersonDestination) private var navigate
    @Environment(\.startVoiceCall) private var call
    @State private var profile = false
    @State private var copied = false
    @State private var reporting = false
    @State private var safety = false
    @State private var removing = false
    @State private var blocking = false
    @State private var members: [ChatMember] = []
    @State private var error: String?
    @State private var busy = false

    var handle: String { MessagesUsername.display(id) }
    var name: String { messages.people.name(ofMatrixID: id) }
    private var sampleAdmin: Bool { messages.isPicture && handle == "dana_whitfield" }
    var group: String? { sampleAdmin ? "Trail Crew" : chat.isGroup ? chat.title : nil }
    var role: String? { sampleAdmin ? "Admin" : members.first { $0.id == id }?.role }
    var direct: Bool { !chat.isGroup && chat.otherPerson == id }
    var canRemove: Bool {
        if sampleAdmin { return true }
        guard let member = members.first(where: { $0.id == id }), !member.isOwner, !member.invited,
              chat.isGroup, !chat.isManaged, chat.channelAccess == nil, id != chat.ownUserID else { return false }
        return ChatRoster.level(of: chat.ownUserID, in: members) >= ChannelPower.owner
    }

    var body: some View {
        let theme = Theme.current
        ScrollView {
            VStack(spacing: Space.s3) {
                PersonFace(photo: messages.people.photo(of: handle), name: name, diameter: Space.s7 * 2)
                Text("@" + handle).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                HStack(spacing: Space.s2) {
                    action("Message", "bubble.left", theme.blue.color) { openChat(calling: false) }
                    action("Call", "phone", theme.teal.color) { openChat(calling: true) }
                    action("Mail", "envelope", theme.clay.color) { go(.mail(handle)) }
                    action("Profile", "person", theme.plum.color) { go(.profile(handle)) }
                }
                GlassGroup {
                    if let group, let role {
                        SettingsRow("Role in " + group, value: role, hasChevron: false)
                        RowLine()
                    }
                    Button { copied = Clipboard.copy("@" + handle) } label: {
                        SettingsRow(copied ? "Copied" : "Copy username", hasChevron: false)
                    }
                    RowLine()
                    Button {
                        if messages.people.lookup?.person(username: handle) != nil { go(.contact(handle)) }
                        else { profile = true }
                    } label: { SettingsRow("Full card") }
                }
                GlassGroup {
                    if canRemove, let group {
                        Button { removing = true } label: { danger("Remove from " + group) }
                        RowLine()
                    }
                    Button { safety = true } label: { HStack { danger("Block or report"); Chevron() } }
                }
                if busy { ProgressView() }
                if let error { Text(error).font(Typeface.caption).foregroundStyle(theme.danger.color) }
                if !messages.isPicture { RequestOffer(model: messages) }
            }.padding(Space.s4)
        }
        .buttonStyle(SoftPress())
        .disabled(busy)
        .sheetHeader(name, onClose: { dismiss() })
        .presentationDetents([.fraction(0.74), .large])
        .presentationDragIndicator(.visible)
        .task {
            guard !messages.isPicture else { return }
            await messages.people.want(matrixIDs: [id])
            if chat.isGroup { members = await chat.loadMembers() }
        }
        .sheet(isPresented: $profile) {
            PersonSheet(matrixID: id, people: messages.people, onMessage: nil)
        }
        .confirmationDialog("Remove " + name + "?", isPresented: $removing, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                guard !messages.isPicture, canRemove else { return }
                Task {
                    if await chat.cancelInvite(id) { dismiss() }
                    else { error = chat.notice }
                }
            }
        }
        .confirmationDialog("Block or report", isPresented: $safety) {
            Button("Block", role: .destructive) { blocking = true }
            Button("Report") { reporting = true }
        }
        .confirmationDialog("Block " + name + " across Messages, Mail and Social?", isPresented: $blocking, titleVisibility: .visible) {
            Button("Block", role: .destructive) {
                Task { if await block() { dismiss(); if direct { onBlocked() } } }
            }
        }
        .sheet(isPresented: $reporting) {
            UnifiedReportSheet(target: .chat(name: direct ? name : chat.title), onReport: { reason in
                guard !messages.isPicture else { return false }
                return await chat.report("@" + handle + " · " + reason.sentence)
            }, onImpersonation: {
                guard !messages.isPicture else { return false }
                return await chat.report("@" + handle + " · Reported for impersonation")
            }, onClose: { reporting = false })
        }
    }

    private func action(_ text: String, _ icon: String, _ color: Color, tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            VStack(spacing: Space.s2) {
                Image(systemName: icon).font(Typeface.headline).foregroundStyle(color)
                Text(text).font(Typeface.caption)
            }.frame(maxWidth: .infinity, minHeight: Space.s8 + Space.s3)
                .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.card))
        }
    }

    private func danger(_ text: String) -> some View {
        Text(text).font(Typeface.tileRow).foregroundStyle(Theme.current.danger.color)
            .frame(maxWidth: .infinity, minHeight: Space.s7, alignment: .leading).contentShape(Rectangle())
    }

    private func go(_ destination: ChatPersonDestination) {
        guard !messages.isPicture, let navigate else { profile = true; return }
        dismiss()
        navigate(destination)
    }

    private func openChat(calling: Bool) {
        guard !messages.isPicture else { dismiss(); return }
        if calling && call == nil { error = "Calls aren’t available right now."; return }
        busy = true
        Task {
            defer { busy = false }
            let room: String? = direct ? chat.chatID : await messages.startChat(with: handle)
            guard let room else { error = messages.notice; return }
            dismiss()
            if calling { call?(room) }
            else if !direct { messages.requestedChat = room }
        }
    }

    private func block() async -> Bool {
        guard !messages.isPicture else { return false }
        let ok = await messages.block(person: id, leaving: direct ? chat.chatID : nil)
        if !ok { error = messages.notice }
        return ok
    }
}
