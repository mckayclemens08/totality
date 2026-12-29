import SwiftUI
import TotalityUI
import TotalityCore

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
                    .mailHomeInsets()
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

    private func list(rows: Int) -> some View {
        let shown = model.homeTileConversations(rows)
        return MailTileList(count: unread.count, empty: shown.isEmpty) {
            ForEach(shown) { row($0) }
        }
    }

    private func row(_ conversation: MailConversation) -> some View {
        MailTileRow(row: MailHomeCopy.Row(conversation, me: model.mailbox.address))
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

/// Only the two visible Inbox rows go into the encrypted Home copy. No bodies or attachments.
public struct MailHomeCopy: Codable, Equatable, Sendable {
    struct Row: Codable, Equatable, Sendable, Identifiable {
        let id: UUID
        let sender: String
        let heading: String
        let subject: String
        let mailbox: UUID?
        let date: Date?
        let unread: Bool

        init(_ conversation: MailConversation, me: String) {
            id = conversation.id
            sender = conversation.sender(me: me).displayName
            heading = conversation.heading(me: me, showingRecipients: false)
            subject = conversation.isUnreadable ? "Can't be opened" : conversation.subject
            mailbox = conversation.latest.outsideAccount?.id
            date = conversation.latest.date
            unread = conversation.isUnread
        }

        init(id: UUID, sender: String) {
            self.id = id
            self.sender = sender
            heading = sender
            subject = ""
            mailbox = nil
            date = nil
            unread = false
        }

        func target(owner: String) -> NotificationTarget {
            NotificationTarget(module: .mail, kind: "conversation", item: id.uuidString, owner: owner, mailbox: mailbox?.uuidString)
        }
    }

    let count: Int
    let rows: [Row]

    @MainActor public init(model: MailModel) {
        count = model.homeUnreadConversations.count
        rows = model.homeTileConversations(2).map { Row($0, me: model.mailbox.address) }
    }

    public init(legacy glance: ModuleGlance) {
        // Old copies held sender names and a count line but no subjects or dates.
        count = Int(glance.lines.first?.split(separator: " ").first.map(String.init) ?? "") ?? 0
        rows = Array(zip(glance.lines, glance.lineTargets).compactMap { name, target -> Row? in
            guard let target, target.module == .mail, target.kind == "conversation",
                  let id = UUID(uuidString: target.item) else { return nil }
            return Row(id: id, sender: name)
        }.prefix(2))
    }
}

extension MailModel {
    func homeTileConversations(_ count: Int) -> [MailConversation] {
        let fresh = Array(homeUnreadConversations.prefix(count))
        guard fresh.count < count else { return fresh }
        let seen = Set(fresh.map(\.id))
        let rest = homeConversations(count).filter { !seen.contains($0.id) }
        return fresh + rest.prefix(count - fresh.count)
    }
}

private struct MailTileList<Rows: View>: View {
    let count: Int
    let empty: Bool
    @ViewBuilder let rows: () -> Rows

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if empty {
                TileQuiet("Mail", line: "Your inbox is empty")
            } else {
                HStack(spacing: Space.s2) {
                    TileHeader("Mail", systemImage: "envelope")
                    if count > 0 { TileCount(count) }
                }
                VStack(alignment: .leading, spacing: 8) { rows() }
                Spacer(minLength: 0)
            }
        }
    }
}

public struct SavedMailHomeTile: View {
    private let copy: MailHomeCopy
    private let owner: String
    private let open: @MainActor (NotificationTarget) -> Void

    public init(copy: MailHomeCopy, owner: String, open: @escaping @MainActor (NotificationTarget) -> Void) {
        self.copy = copy
        self.owner = owner
        self.open = open
    }

    public var body: some View {
        MailTileList(count: copy.count, empty: copy.rows.isEmpty) {
            ForEach(copy.rows) { row in
                MailTileRow(row: row)
                    .tileLink((row.unread ? "Unread, " : "") + row.heading + " " + row.subject) {
                        open(row.target(owner: owner))
                    }
            }
        }
        .mailHomeInsets()
    }
}

/// One conversation: colored icon square, sender, subject, and time (approved mockup, 2026-12-26).
private struct MailTileRow: View {
    let row: MailHomeCopy.Row

    var body: some View {
        let theme = Theme.current
        let badge = Self.badge(for: row.sender, theme: theme)
        HStack(spacing: Space.s3) {
            TileIconSquare(badge.icon, color: badge.color, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.heading)
                    .font(.custom("Geist", size: 15, relativeTo: .subheadline).weight(.semibold))
                    .foregroundStyle(theme.textPrimary.color)
                Text(row.subject)
                    .font(.custom("Geist", size: 14, relativeTo: .footnote))
                    .foregroundStyle(theme.textSecondary.color)
            }
            .lineLimit(1)
            Spacer(minLength: Space.s1)
            Text(row.date.map { MailDate.short($0, now: Date()) } ?? "")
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

private extension View {
    func mailHomeInsets() -> some View {
        self
            .padding(EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}
