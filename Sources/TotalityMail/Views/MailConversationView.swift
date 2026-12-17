import SwiftUI
import TotalityCore
import TotalityUI

/// An open conversation. The newest message and anything unread start open, and the rest fold to a line.
struct MailConversationView: View {
    let id: UUID
    let model: MailModel
    @Binding var revealedMessage: MailMessageReference?
    let isPushed: Bool
    let onOpenLink: (URL) -> Void
    let onWrite: (MailComposer) -> Void
    let onClose: () -> Void

    @State private var open = Set<UUID>()
    @State private var confirmingDelete = false
    @State private var remindDraft: RemindMeDraft?
    @Environment(\.dynamicTypeSize) private var typeSize

    private var conversation: MailConversation? {
        model.mailbox.conversation(id, in: model.place)
    }

    var body: some View {
        Group {
            if let conversation {
                VStack(spacing: 0) {
                    header(for: conversation)
                    ScrollViewReader { scroll in
                        ScrollView {
                            VStack(alignment: .leading, spacing: Metric.tileGap) {
                                if conversation.isUnreadable && !hasReadableTarget(in: conversation) {
                                    unreadable
                                } else {
                                    heading(for: conversation)
                                    ForEach(conversation.messages) { message in
                                        MailMessageView(
                                            message: message, model: model, isOpen: open.contains(message.id),
                                            onToggle: { toggle(message) }, onOpenLink: onOpenLink
                                        )
                                        .id(message.id)
                                    }
                                }
                            }
                            .padding(Space.s4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .onChange(of: revealedMessage, initial: true) {
                            guard let target = revealedMessage,
                                  conversation.messages.contains(where: { $0.id == target.id }) else { return }
                            open.insert(target.id)
                            scroll.scrollTo(target.id, anchor: .top)
                        }
                    }
                    .safeAreaInset(edge: .bottom, spacing: 0) { actionBar(for: conversation) }
                    .edgeSwipeBack(isPushed ? onClose : nil)
                }
                .confirmationDialog("Permanently delete this conversation?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                    Button("Delete permanently", role: .destructive) {
                        Task {
                            await model.deleteForever([conversation])
                            closeIfGone()
                        }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text(OutsideWording.deletingForever(conversation.messages))
                }
                .task(id: conversation.id) {
                    open.formUnion(conversation.messages.filter { $0.marks.isUnread || $0.id == conversation.latest.id }.map(\.id))
                    await model.markRead(conversation)
                }
            } else {
                Color.clear.onAppear(perform: onClose)
            }
        }
        .background(Backdrop())
        #if os(iOS)
        .toolbar(isPushed ? .hidden : .automatic, for: .navigationBar)
        #endif
    }

    private func hasReadableTarget(in conversation: MailConversation) -> Bool {
        conversation.messages.contains { $0.id == revealedMessage?.id && !$0.isUnreadable }
    }

    private func header(for conversation: MailConversation) -> some View {
        HStack(spacing: Space.s2) {
            HeaderButton("Back", systemImage: "chevron.left", action: onClose)
            Spacer(minLength: 0)
            HeaderMenu("More", systemImage: "ellipsis") {
                if !conversation.isUnreadable, conversation.latest.marks.folder != .drafts {
                    let message = conversation.latest
                    let me = model.mailbox.address
                    if MailDraft.replyAll(to: message, me: me).recipients.count > MailDraft.reply(to: message, me: me).recipients.count {
                        Button("Reply all", systemImage: "arrowshape.turn.up.left.2") {
                            onWrite(.reply(to: message, all: true, in: model))
                        }
                        Divider()
                    }
                }
                if !conversation.isUnreadable {
                    Button("Remind me", systemImage: "bell") {
                        let from = conversation.latest.from
                        remindDraft = RemindMeDraft(
                            target: NotificationTarget(module: .mail, kind: "conversation", item: conversation.id.uuidString),
                            title: conversation.subject, source: "Mail · " + (from.name.isEmpty ? from.address : from.name)
                        )
                    }
                }
                MailActionButtons(model: model, conversations: [conversation]) { confirmingDelete = true }
            }
            .sheet(item: $remindDraft) { draft in
                RemindMeSheet(draft: draft) { remindDraft = nil }
            }
        }
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s2)
    }

    private func heading(for conversation: MailConversation) -> some View {
        VStack(alignment: .leading, spacing: Metric.tileGap) {
            Text(conversation.subject)
                .font(Typeface.screenTitle)
                .foregroundStyle(Theme.current.textPrimary.color)
                .textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
            Text(conversation.latest.outsideAccount?.provider.name ?? "Totality")
                .font(Typeface.tileLabel)
                .tracking(Typeface.tileLabelTracking)
                .textCase(.uppercase)
                .foregroundStyle(Theme.current.textSecondary.color)
                .padding(.horizontal, Space.s3)
                .padding(.vertical, Space.s1)
                .background(Theme.current.highlight.color, in: Capsule())
        }
    }

    private var unreadable: some View {
        MailStateView(
            systemImage: "lock.slash", title: "This message can't be opened",
            detail: "Its seal didn't open with this device's key, so Totality can't tell who sent it or what it says. It may have been damaged on the way."
        )
    }

    private func actionBar(for conversation: MailConversation) -> some View {
        let message = conversation.latest
        let canAnswer = !conversation.isUnreadable && message.marks.folder != .drafts
        let place = model.place
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .trailing, spacing: Space.s2))
            : AnyLayout(HStackLayout(spacing: Space.s2))
        return layout {
            if canAnswer {
                HeaderPill("Reply", isProminent: true, expands: true) {
                    onWrite(.reply(to: message, all: false, in: model))
                }
                HeaderPill("Forward") {
                    Task { onWrite(await .forward(message, in: model)) }
                }
            }
            if MailActions.canArchive(in: place) {
                HeaderButton("Archive", systemImage: "archivebox") { run(.archive, on: conversation) }
            } else if place == .folder(.trash) || place == .folder(.spam) {
                HeaderButton(place == .folder(.spam) ? "Not spam" : "Restore", systemImage: "tray.and.arrow.down") {
                    run(.move(.inbox), on: conversation)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s2)
        .background(Backdrop())
    }

    private func run(_ action: MailAction, on conversation: MailConversation) {
        Task {
            await model.perform(action, on: [conversation])
            closeIfGone()
        }
    }

    private func toggle(_ message: MailMessage) {
        withMotion(Motion.snappy) {
            if open.remove(message.id) == nil { open.insert(message.id) }
        }
    }

    private func closeIfGone() {
        if conversation == nil { onClose() }
    }
}
