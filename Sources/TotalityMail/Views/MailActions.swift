import SwiftUI
import TotalityCore
import TotalityUI

/// Which actions make sense where. Anything sitting in Trash or Spam goes back rather than further.
enum MailActions {
    static func canArchive(in place: MailPlace) -> Bool {
        switch place {
        case .folder(.archive), .folder(.sent), .folder(.drafts), .folder(.spam), .folder(.trash): false
        default: true
        }
    }

    /// Sent mail and drafts stay where they are, so there's nothing to move.
    static func canMove(in place: MailPlace) -> Bool {
        place != .folder(.sent) && place != .folder(.drafts)
    }

    static func canReportSpam(in place: MailPlace) -> Bool {
        switch place {
        case .folder(.spam), .folder(.trash), .folder(.sent), .folder(.drafts): false
        default: true
        }
    }

    static func canDeleteForever(in place: MailPlace) -> Bool {
        place == .folder(.trash) || place == .folder(.spam)
    }
}

/// Everywhere a conversation can go. Where it already is isn't offered.
struct MailMoveButtons: View {
    let model: MailModel
    let conversations: [MailConversation]

    var body: some View {
        let mailbox = model.mailbox
        let own = mailbox.settings.folders.map { MailFolder.own($0.id) }.filter(model.isShown)
        ForEach([MailFolder.inbox, .archive] + own, id: \.self) { folder in
            if model.place != .folder(folder) {
                Button(mailbox.name(of: folder)) {
                    Task { await model.perform(.move(folder), on: conversations) }
                }
            }
        }
    }
}

/// The full set, for context menus and the reader's More menu.
struct MailActionButtons: View {
    let model: MailModel
    let conversations: [MailConversation]
    var onDeleteForever: (() -> Void)?

    private func run(_ action: MailAction) {
        Task { await model.perform(action, on: conversations) }
    }

    private var sender: MailAddress? {
        guard conversations.count == 1, let conversation = conversations.first, !conversation.isUnreadable else { return nil }
        let sender = conversation.sender(me: model.mailbox.address)
        return sender.key == model.mailbox.address.lowercased() ? nil : sender
    }

    var body: some View {
        let place = model.place
        let anyUnread = conversations.contains(where: \.isUnread)
        let anyStarred = conversations.contains(where: \.isStarred)
        if conversations.count == 1, let conversation = conversations.first, !conversation.isUnreadable {
            AskTotalityMenuButton(context: AIAskContext(
                id: conversation.id.uuidString, module: .mail, allowsOneTimeRead: false
            ))
        }
        if model.canAddToTasks, conversations.count == 1, let conversation = conversations.first, !conversation.isUnreadable {
            Button("Add to Tasks", systemImage: "checkmark.circle") {
                Task { await model.addToTasks(conversation, waiting: false) }
            }
            Button("Add as waiting for reply", systemImage: "hourglass") {
                Task { await model.addToTasks(conversation, waiting: true) }
            }
            Divider()
        }
        if MailActions.canArchive(in: place) {
            Button("Archive", systemImage: "archivebox") { run(.archive) }
        }
        if place == .folder(.trash) || place == .folder(.spam) {
            Button(place == .folder(.spam) ? "Not spam" : "Restore", systemImage: "tray.and.arrow.down") { run(.move(.inbox)) }
        }
        Button(anyUnread ? "Mark as read" : "Mark as unread", systemImage: anyUnread ? "envelope.open" : "envelope.badge") {
            run(anyUnread ? .markRead : .markUnread)
        }
        Button(anyStarred ? "Remove star" : "Star", systemImage: anyStarred ? "star.slash" : "star") {
            run(anyStarred ? .unstar : .star)
        }
        if MailActions.canMove(in: place) {
            Menu("Move to", systemImage: "folder") {
                MailMoveButtons(model: model, conversations: conversations)
            }
        }
        Divider()
        if MailActions.canReportSpam(in: place) {
            Button("Report spam", systemImage: "exclamationmark.octagon") { run(.reportSpam) }
        }
        if let sender, !model.mailbox.settings.blockedSenders.contains(sender.key) {
            Button("Block \(sender.displayName)", systemImage: "hand.raised") {
                Task { await model.block(sender) }
            }
        }
        if place != .folder(.trash) {
            Button("Move to trash", systemImage: "trash", role: .destructive) { run(.trash) }
        }
        if MailActions.canDeleteForever(in: place), let onDeleteForever {
            Button("Delete permanently", systemImage: "trash.slash", role: .destructive, action: onDeleteForever)
        }
    }
}

/// Bulk actions keep their targets fixed while a menu or confirmation is open.
struct MailActionBar: View {
    let model: MailModel
    let conversations: [MailConversation]
    @State private var deleting: [MailConversation]?

    private func run(_ action: MailAction) {
        Task { await model.perform(action, on: conversations) }
    }

    var body: some View {
        let place = model.place
        HStack(spacing: Space.s2) {
            if MailActions.canArchive(in: place) {
                HeaderPill("Archive", expands: true) { run(.archive) }
            } else if place == .folder(.trash) || place == .folder(.spam) {
                HeaderPill(place == .folder(.spam) ? "Not spam" : "Restore", expands: true) { run(.move(.inbox)) }
            }
            let movable = MailActions.canMove(in: place)
            Menu {
                if movable {
                    MailMoveButtons(model: model, conversations: conversations)
                    Divider()
                }
                Button("Mark as read", systemImage: "envelope.open") { run(.markRead) }
                Button("Mark as unread", systemImage: "envelope.badge") { run(.markUnread) }
                Button("Star", systemImage: "star") { run(.star) }
                Button("Remove star", systemImage: "star.slash") { run(.unstar) }
                Menu("More") {
                    MailActionButtons(model: model, conversations: conversations) { deleting = conversations }
                }
            } label: {
                Text(movable ? "Move" : "More")
                    .font(Typeface.tileRow.weight(.semibold))
                    .foregroundStyle(Theme.current.textPrimary.color)
                    .frame(maxWidth: .infinity, minHeight: Metric.headerButton)
                    .neumorphic(.raised, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Includes read, unread, star and more actions")
            if place == .folder(.trash) {
                HeaderPill("Delete", expands: true, isDestructive: true) { deleting = conversations }
            } else {
                HeaderPill("Trash", expands: true, isDestructive: true) { run(.trash) }
            }
        }
        .disabled(conversations.isEmpty)
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s1)
        .confirmsPermanentDelete($deleting, title: {
            $0.count == 1 ? "Delete this conversation permanently?" : "Delete \($0.count) conversations permanently?"
        }, detail: { OutsideWording.deletingForever($0.flatMap(\.messages)) }) { rows in
            Task {
                if place == .folder(.trash) { await model.deleteTrashed(rows) }
                else { await model.deleteForever(rows) }
            }
        }
    }
}
