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
        model.listedConversation(id)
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
                .confirmsPermanentDelete(
                    "Delete this conversation permanently?", detail: OutsideWording.deletingForever(conversation.messages), isPresented: $confirmingDelete
                ) {
                    Task {
                        await model.deleteForever([conversation])
                        closeIfGone()
                    }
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
        .onAppear { setReaderVisible(true) }
        .onDisappear { setReaderVisible(false) }
        #if os(iOS)
        .toolbar(isPushed ? .hidden : .automatic, for: .navigationBar)
        #endif
    }

    // The split view keeps its inbox alongside the reader.
    func setReaderVisible(_ visible: Bool) {
        guard isPushed else { return }
        if visible {
            model.pushedConversationID = id
        } else if model.pushedConversationID == id {
            model.pushedConversationID = nil
        }
    }

    private func hasReadableTarget(in conversation: MailConversation) -> Bool {
        conversation.messages.contains { $0.id == revealedMessage?.id && !$0.isUnreadable }
    }

    private func header(for conversation: MailConversation) -> some View {
        HStack(spacing: Space.s2) {
            HeaderButton("Back", systemImage: "chevron.left", action: onClose)
            VStack(spacing: Space.hairline) {
                Text(conversation.subject).font(Typeface.callout.bold()).accessibilityAddTraits(.isHeader)
                    .lineLimit(3)
                    .textSelection(.enabled)
                Text(conversation.messages.count == 1 ? "1 message" : "\(conversation.messages.count) messages")
                    .font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            if MailActions.canArchive(in: model.place) {
                HeaderButton("Archive", systemImage: "archivebox") { run(.archive, on: conversation) }
            } else if model.place == .folder(.trash) || model.place == .folder(.spam) {
                HeaderButton(model.place == .folder(.spam) ? "Not spam" : "Restore", systemImage: "tray.and.arrow.down") {
                    run(.move(.inbox), on: conversation)
                }
            }
            HeaderMenu("More", systemImage: "ellipsis") {
                if !conversation.isUnreadable {
                    let message = conversation.latest
                    if case .html(let html, _) = message.body, MailHTML.hasRemoteImages(html),
                       model.mailbox.allowsAlwaysLoad(for: message), !model.mailbox.loadsImages(for: message) {
                        Button("Always load pictures from \(message.from.address)", systemImage: "photo") {
                            Task { await model.alwaysLoadImages(from: message.from) }
                        }
                    }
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

    private var unreadable: some View {
        MailStateView(
            systemImage: "lock.slash", title: "This message can't be opened",
            detail: "Its seal didn't open with this device's key, so Totality can't tell who sent it or what it says. It may have been damaged on the way."
        )
    }

    private func actionBar(for conversation: MailConversation) -> some View {
        let message = conversation.latest
        let canAnswer = !conversation.isUnreadable && message.marks.folder != .drafts
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .trailing, spacing: Space.s2))
            : AnyLayout(HStackLayout(spacing: Space.s2))
        return layout {
            if canAnswer {
                HeaderPill("Reply", systemImage: "arrowshape.turn.up.left", isProminent: true, expands: true) {
                    onWrite(.reply(to: message, all: false, in: model))
                }
                HeaderPill("Reply all", expands: true) {
                    onWrite(.reply(to: message, all: true, in: model))
                }
                HeaderPill("Forward", expands: true) {
                    Task { onWrite(await .forward(message, in: model)) }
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
