import SwiftUI
import TotalityUI

/// Messages' home tile at each size (redesign, 2026-11-17). Small shows faces of who's written, and the
/// newest chat with how many are new. Medium lists the two newest chats, and large as many as fit, each
/// with its face, last line, time and the accent dot when something's unread. Faces come from the
/// people's public profiles, through `MessagesPeople`. Looking at the tile doesn't mark anything read,
/// and nothing is sent from it.
public struct MessagesHomeTile: View {
    private static let mostRows = 8
    private static let smallFaces = 3

    private let model: MessagesModel
    private let size: TileSize
    private let onOpen: @MainActor () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// `onOpen` brings Messages up after a chat has been asked for.
    public init(model: MessagesModel, size: TileSize, onOpen: @escaping @MainActor () -> Void = {}) {
        self.model = model
        self.size = size
        self.onOpen = onOpen
    }

    public var body: some View {
        Group {
            if model.chats.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    TileHeader("Messages", systemImage: "bubble.left")
                    MessagesTileEmpty(hasRequests: !model.requests.isEmpty)
                }
                .tilePadding()
            } else if dynamicTypeSize.isAccessibilitySize, let chat = model.chats.first {
                accessiblePreview(chat).tilePadding()
            } else {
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
    }

    private func open(_ chat: ChatSummary) {
        model.requestedChat = chat.id
        onOpen()
    }

    private func photo(of chat: ChatSummary) -> Data? {
        chat.otherPerson.flatMap { model.people.profile(ofMatrixID: $0)?.photo }
    }

    private static func newLine(_ count: Int) -> String {
        count == 1 ? "1 new message" : "\(count) new messages"
    }

    private func accessiblePreview(_ chat: ChatSummary) -> some View {
        let theme = Theme.current
        let detail = line(for: chat)
        let status = chat.unread > 0 ? Self.newLine(chat.unread) : "Open conversation"
        return VStack(alignment: .leading, spacing: Metric.tileRowGap) {
            TileHeader("Messages", systemImage: "bubble.left")
            ViewThatFits(in: .vertical) {
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(chat.title)
                        .font(Typeface.headline)
                        .foregroundStyle(theme.textPrimary.color)
                    Text(detail)
                        .font(Typeface.tileDetail)
                        .foregroundStyle(chat.unread > 0 ? theme.accent.color : theme.textSecondary.color)
                }
                .fixedSize(horizontal: false, vertical: true)
                Text(status)
                    .font(Typeface.tileDetail)
                    .foregroundStyle(chat.unread > 0 ? theme.accent.color : theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .tileLink(chat.unread > 0 ? "\(chat.title), \(status)" : label(chat)) { open(chat) }
        }
    }

    // MARK: Small: faces and the newest

    private var small: some View {
        let theme = Theme.current
        let faces = model.homeFaces
        let lead = faces.chats.first
        return VStack(alignment: .leading, spacing: 0) {
            TileHeader("Messages", systemImage: "bubble.left")
            HStack(spacing: -Space.s3) {
                // Overlapped, the newest on top, each on a ring of the tile's own surface.
                ForEach(Array(faces.chats.prefix(Self.smallFaces).enumerated()), id: \.element.id) { index, chat in
                    PersonFace(photo: photo(of: chat), name: model.people.title(of: chat), diameter: Space.s6 + Space.s1)
                        .padding(Space.s1 / 2)
                        .background(Circle().fill(theme.surface.color))
                        .zIndex(Double(-index))
                        .tileLink(model.people.title(of: chat)) { open(chat) }
                }
            }
            .padding(.top, Space.s3)
            .padding(.leading, Space.s1 / 2)
            Spacer(minLength: Space.s2)
            if let lead {
                VStack(alignment: .leading, spacing: 0) {
                    Text(model.people.title(of: lead))
                        .font(Typeface.caption.weight(.bold))
                        .foregroundStyle(theme.textPrimary.color)
                    Text(lead.unread > 0 ? Self.newLine(lead.unread) : (model.homeLastLine(of: lead) ?? ""))
                        .font(Typeface.tileDetail.weight(lead.unread > 0 ? .semibold : .regular))
                        .foregroundStyle(lead.unread > 0 ? theme.accent.color : theme.textSecondary.color)
                }
                .lineLimit(1)
                .tileLink(lead.unread > 0 ? "\(model.people.title(of: lead)), \(Self.newLine(lead.unread))" : model.people.title(of: lead)) { open(lead) }
            }
        }
    }

    // MARK: Medium and large: the newest chats

    private func list(rows: Int) -> some View {
        let shown = Array(model.chats.prefix(rows))
        return VStack(alignment: .leading, spacing: 10) {
            TileHeader("Messages", systemImage: "bubble.left")
            VStack(alignment: .leading, spacing: 8) {
                ForEach(shown) { chat in
                    MessagesTileRow(chat: chat, title: model.people.title(of: chat), photo: photo(of: chat), line: line(for: chat))
                        .tileLink(label(chat)) { open(chat) }
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func line(for chat: ChatSummary) -> String {
        if let last = model.homeLastLine(of: chat), !last.isEmpty { return last }
        return chat.unread > 0 ? Self.newLine(chat.unread) : " "
    }

    private func label(_ chat: ChatSummary) -> String {
        let line = model.homeLastLine(of: chat).map { ": \($0)" } ?? ""
        return (chat.unread > 0 ? "Unread, \(model.people.title(of: chat))" : model.people.title(of: chat)) + line
    }
}

private struct MessagesTileEmpty: View {
    let hasRequests: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let theme = Theme.current
        let title = hasRequests ? "Message request" : "No chats yet"
        VStack(alignment: .leading, spacing: Space.s1) {
            Text(title)
                .font(Typeface.headline)
                .foregroundStyle(theme.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
            if !dynamicTypeSize.isAccessibilitySize {
                Text(hasRequests ? "Open Messages to see who it's from." : "Start one with someone's username.")
                    .font(Typeface.tileDetail)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
    }
}

/// One chat: its face, its name, the preview line, time, and the unread dot on the right (approved mockup, 2026-12-26).
private struct MessagesTileRow: View {
    let chat: ChatSummary
    let title: String
    let photo: Data?
    let line: String

    var body: some View {
        let theme = Theme.current
        let isUnread = chat.unread > 0
        HStack(spacing: Space.s3) {
            PersonFace(photo: photo, name: title, diameter: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.custom("Geist", size: 16, relativeTo: .callout).weight(.semibold))
                    .foregroundStyle(theme.textPrimary.color)
                Text(line)
                    .font(.custom("Geist", size: 14, relativeTo: .subheadline).weight(isUnread ? .medium : .regular))
                    .foregroundStyle(isUnread ? theme.textPrimary.color : theme.textSecondary.color)
            }
            .lineLimit(1)
            Spacer(minLength: Space.s1)
            VStack(alignment: .trailing, spacing: 6) {
                if let time = chat.lastActivity {
                    Text(MessagesTime.short(time))
                        .font(.custom("Geist", size: 13, relativeTo: .footnote))
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                }
                Circle()
                    .fill(isUnread ? theme.accent.color : Color.clear)
                    .frame(width: 9, height: 9)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
    }
}
