import SwiftUI
import TotalityUI

/// Mail's home tile at each size (redesign, 2026-11-17). Small is the unread count and the newest
/// sender. Medium lists the two newest, and large as many as fit: unread first with the accent dot,
/// then the most recent read ones. Only the Inbox shows, so nothing from Spam or Trash reaches the home
/// page, and nothing is sent or deleted from here.
///
/// Senders show as initials. Mail carries no pictures of people, and looking a sender up in the profile
/// directory would tell it who writes to whom.
public struct MailHomeTile: View {
    private static let mostRows = 8

    private let model: MailModel
    private let size: TileSize
    private let onOpen: @MainActor () -> Void

    /// `onOpen` brings Mail up after a conversation has been asked for.
    public init(model: MailModel, size: TileSize, onOpen: @escaping @MainActor () -> Void = {}) {
        self.model = model
        self.size = size
        self.onOpen = onOpen
    }

    private var unread: [MailConversation] {
        model.homeUnreadConversations
    }

    private var header: String {
        let count = unread.count
        return count == 0 ? "Mail" : "Mail · \(count) new"
    }

    public var body: some View {
        Group {
            switch size {
            case .small: small.tilePadding()
            case .medium:
                list(rows: 2)
                    .padding(EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            case .large: list(rows: Self.mostRows).tilePadding()
            }
        }
    }

    private func open(_ conversation: MailConversation) {
        model.requestFromHome(conversation.id)
        onOpen()
    }

    // MARK: Small: the count and who it's from

    private var small: some View {
        let theme = Theme.current
        let count = unread.count
        let newest = unread.first ?? model.homeRows.conversations.first
        return VStack(alignment: .leading, spacing: 0) {
            TileHeader("Mail", systemImage: "envelope")
            Text("\(count)")
                .font(Typeface.display)
                .monospacedDigit()
                .foregroundStyle(count == 0 ? theme.textSecondary.color : theme.textPrimary.color)
                .padding(.top, Space.s2)
            Text(count == 0 ? "All caught up" : count == 1 ? "new message" : "new messages")
                .font(Typeface.tileDetail)
                .foregroundStyle(theme.textSecondary.color)
            Spacer(minLength: Space.s2)
            if let newest {
                VStack(alignment: .leading, spacing: 0) {
                    Text(newest.heading(me: model.mailbox.address, showingRecipients: false))
                        .font(Typeface.caption.weight(.semibold))
                        .foregroundStyle(theme.textPrimary.color)
                    Text(newest.isUnreadable ? "Can't be opened" : newest.subject)
                        .font(Typeface.micro)
                        .foregroundStyle(theme.textSecondary.color)
                }
                .lineLimit(1)
                .tileLink(mailTileLabel(newest, in: model)) { open(newest) }
            }
        }
        .accessibilityElement(children: .contain)
    }

    // MARK: Medium and large: the newest, unread first

    /// Unread first, then the most recent of the rest, so a large tile is full even when little is new.
    private func conversations(_ count: Int) -> [MailConversation] {
        let fresh = Array(unread.prefix(count))
        guard fresh.count < count else { return fresh }
        let seen = Set(fresh.map(\.id))
        let rest = model.homeConversations(count).filter { !seen.contains($0.id) }
        return fresh + rest.prefix(count - fresh.count)
    }

    private func list(rows: Int) -> some View {
        let shown = conversations(rows)
        let count = unread.count
        return VStack(alignment: .leading, spacing: 10) {
            if shown.isEmpty {
                TileQuiet("Mail", line: "Your inbox is empty")
            } else {
                HStack(spacing: Space.s2) {
                    TileHeader("Mail", systemImage: "envelope")
                    if count > 0 {
                        TileCount(count)
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(shown) { row($0) }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func row(_ conversation: MailConversation) -> some View {
        MailTileRow(conversation: conversation, me: model.mailbox.address)
            .contentShape(Rectangle())
            .onTapGesture { open(conversation) }
            .contextMenu {
                if conversation.isUnread {
                    Button("Mark read", systemImage: "envelope.open") {
                        Task { await model.performFromHome(.markRead, on: conversation) }
                    }
                }
                Button("Archive", systemImage: "archivebox") {
                    Task { await model.performFromHome(.archive, on: conversation) }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(mailTileLabel(conversation, in: model))
            .accessibilityAddTraits(.isButton)
            .tileControl()
    }
}

/// The unread count as the tile's words, for the count and for VoiceOver.
func mailCountLine(_ count: Int) -> String {
    switch count {
    case 0: "No unread mail"
    case 1: "1 unread"
    default: "\(count) unread"
    }
}

/// What VoiceOver reads for a conversation on a tile.
@MainActor
func mailTileLabel(_ conversation: MailConversation, in model: MailModel) -> String {
    let who = conversation.heading(me: model.mailbox.address, showingRecipients: false)
    let place = conversation.latest.outsideAccount.map { ", in \($0.provider.name)" } ?? ""
    return (conversation.isUnread ? "Unread, \(who): \(conversation.subject)" : "\(who): \(conversation.subject)") + place
}

/// One conversation: colored icon square, sender, subject, and time (approved mockup, 2026-12-26).
private struct MailTileRow: View {
    let conversation: MailConversation
    let me: String

    var body: some View {
        let theme = Theme.current
        let sender = conversation.sender(me: me)
        let badge = Self.badge(for: sender.displayName, theme: theme)
        HStack(spacing: Space.s3) {
            TileIconSquare(badge.icon, color: badge.color, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(conversation.heading(me: me, showingRecipients: false))
                    .font(.custom("Geist", size: 15, relativeTo: .subheadline).weight(.semibold))
                    .foregroundStyle(theme.textPrimary.color)
                Text(conversation.isUnreadable ? "Can't be opened" : conversation.subject)
                    .font(.custom("Geist", size: 14, relativeTo: .footnote))
                    .foregroundStyle(theme.textSecondary.color)
            }
            .lineLimit(1)
            Spacer(minLength: Space.s1)
            Text(MailDate.short(conversation.latest.date, now: Date()))
                .font(.custom("Geist", size: 13, relativeTo: .footnote))
                .foregroundStyle(theme.textSecondary.color)
                .lineLimit(1)
                .frame(maxHeight: .infinity, alignment: .top)
                .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
    }

    private static func badge(for name: String, theme: Theme) -> (icon: String, color: Color) {
        let lower = name.lowercased()
        if lower.contains("book") || lower.contains("read") || lower.contains("library") {
            return ("book", theme.plum.color)
        }
        if lower.contains("ranger") || lower.contains("trail") || lower.contains("park") {
            return ("figure.hiking", theme.pine.color)
        }
        let palette: [(String, Color)] = [
            ("envelope", theme.blue.color),
            ("figure.hiking", theme.pine.color),
            ("book", theme.plum.color),
            ("tag", theme.clay.color),
            ("doc", theme.gold.color),
            ("paperplane", theme.teal.color),
        ]
        let sum = name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return palette[sum % palette.count]
    }
}
