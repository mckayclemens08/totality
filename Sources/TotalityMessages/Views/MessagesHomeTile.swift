import SwiftUI
import TotalityUI
import TotalityCore

public struct MessagesHomeCopy: Codable, Sendable, Equatable {
    struct Row: Codable, Sendable, Equatable, Identifiable {
        let id: String
        let person: String?
        let title: String
        let preview: String?
        let unread: Int
        let lastActivity: Date?
        let photo: Data?

        func target(owner: String) -> NotificationTarget {
            NotificationTarget(module: .messages, kind: "chat", item: id, owner: owner)
        }
    }

    let rows: [Row]
    let hasRequests: Bool
    public var hasRows: Bool { !rows.isEmpty }

    @MainActor public init(model: MessagesModel, archived: Set<String>, previous: MessagesHomeCopy? = nil) {
        let visible = ChatPlacement.arrange(model.filtered(""), pinned: ChatPlacement.pinned(model.placementDefaults),
                                            archived: archived, muted: model.mutedChats).main
        rows = visible.filter { !$0.isRequest && !model.removedRooms.contains($0.id) }.prefix(2).map {
            Self.row($0, in: model, previous: previous)
        }
        hasRequests = !model.requests.isEmpty
    }

    @MainActor static func row(_ chat: ChatSummary, in model: MessagesModel, previous: MessagesHomeCopy? = nil) -> Row {
        // Profiles normally open after the connector returns. Bridge only that gap, and only
        // for the same person. A loaded profile with no photo must clear the old picture.
        let handle = chat.otherPerson.flatMap { MessagesPeople.handle(of: $0) }
        let profileLoaded = handle.flatMap { model.people.entries[$0] } != nil
        let prior = !profileLoaded && model.connectedService == nil && handle != nil && !chat.isGroup
            ? previous?.rows.first { $0.id == chat.id && $0.person == chat.otherPerson } : nil
        return Row(id: chat.id, person: chat.otherPerson, title: prior?.title ?? model.people.title(of: chat),
            preview: model.homeLastLine(of: chat),
            unread: chat.unread, lastActivity: chat.lastActivity,
            photo: prior?.photo ?? chat.otherPerson.flatMap { model.people.profile(ofMatrixID: $0)?.photo })
    }

    public init(legacy glance: ModuleGlance, archived: Set<String>) {
        hasRequests = glance.lines.first?.hasSuffix("request") == true || glance.lines.first?.hasSuffix("requests") == true
        rows = Array(zip(glance.lines, glance.lineTargets).compactMap { title, target -> Row? in
            guard let target, target.module == .messages, target.kind == "chat",
                  !archived.contains(target.item) else { return nil }
            return Row(id: target.item, person: nil, title: title, preview: nil, unread: 0, lastActivity: nil, photo: nil)
        }.prefix(2))
    }

    public func excluding(_ archived: Set<String>, muted: Set<String> = [], removed: Set<String> = []) -> Self {
        let summaries = rows.map { ChatSummary(id: $0.id, title: $0.title, unread: $0.unread) }
        let visible = ChatPlacement.arrange(summaries, pinned: [], archived: archived, muted: muted).main
        let ids = Set(visible.map(\.id)).subtracting(removed)
        return Self(rows: rows.filter { ids.contains($0.id) }, hasRequests: hasRequests)
    }

    private init(rows: [Row], hasRequests: Bool) {
        self.rows = rows
        self.hasRequests = hasRequests
    }
}

/// Messages' home tile at each size (redesign, 2026-11-17). Small shows faces of who's written, and the
/// newest chat with how many are new. Medium lists the two newest chats, and large as many as fit, each
/// with its face, last line, time and the accent dot when something's unread. Faces come from the
/// people's public profiles, through `MessagesPeople`. Looking at the tile doesn't mark anything read,
/// and nothing is sent from it.
public struct MessagesHomeTile: View {
    private static let mostRows = 8
    private static let smallFaces = 3

    private var previous: MessagesHomeCopy?
    private var saved: MessagesHomeCopy?
    private var openSaved: (@MainActor (MessagesHomeCopy.Row) -> Void)?
    private let model: MessagesModel
    private let size: TileSize
    private let onOpen: @MainActor () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// `onOpen` brings Messages up after a chat has been asked for.
    public init(model: MessagesModel, size: TileSize, previous: MessagesHomeCopy? = nil, onOpen: @escaping @MainActor () -> Void = {}) {
        self.previous = previous
        self.model = model
        self.size = size
        self.onOpen = onOpen
    }

    public init(model: MessagesModel, saved: MessagesHomeCopy, owner: String,
                open: @escaping @MainActor (NotificationTarget) -> Void) {
        self.init(model: model, size: .medium)
        self.saved = saved
        self.openSaved = { open($0.target(owner: owner)) }
    }

    private var rows: [MessagesHomeCopy.Row] {
        if let saved { return saved.rows }
        let archived = ChatPlacement.archived(model.placementDefaults)
        if size == .medium { return MessagesHomeCopy(model: model, archived: archived, previous: previous).rows }
        return model.visibleChats(archived: archived).prefix(Self.mostRows).map { MessagesHomeCopy.row($0, in: model) }
    }

    public var body: some View {
        Group {
            if rows.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    TileHeader("Messages", systemImage: "bubble.left")
                    MessagesTileEmpty(hasRequests: saved?.hasRequests ?? (!model.requests.isEmpty))
                }
                .tilePadding()
            } else if dynamicTypeSize.isAccessibilitySize, let chat = rows.first {
                accessiblePreview(chat).tilePadding()
            } else {
                switch size {
                case .small: small.tilePadding()
                case .medium:
                    list
                        .padding(EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                case .large: list.tilePadding()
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

    private func open(_ row: MessagesHomeCopy.Row) {
        if let openSaved { openSaved(row) }
        else {
            model.requestedChat = row.id
            onOpen()
        }
    }

    private func accessiblePreview(_ chat: MessagesHomeCopy.Row) -> some View {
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

    private var list: some View {
        VStack(alignment: .leading, spacing: 10) {
            TileHeader("Messages", systemImage: "bubble.left")
            VStack(alignment: .leading, spacing: 8) {
                ForEach(rows) { chat in
                    MessagesTileRow(chat: chat, line: line(for: chat))
                        .tileLink(label(chat)) { open(chat) }
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func line(for chat: MessagesHomeCopy.Row) -> String {
        if let last = chat.preview, !last.isEmpty { return last }
        return chat.unread > 0 ? Self.newLine(chat.unread) : " "
    }

    private func label(_ chat: MessagesHomeCopy.Row) -> String {
        let line = chat.preview.map { ": \($0)" } ?? ""
        return (chat.unread > 0 ? "Unread, \(chat.title)" : chat.title) + line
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
    let chat: MessagesHomeCopy.Row
    let line: String

    var body: some View {
        let theme = Theme.current
        let isUnread = chat.unread > 0
        HStack(spacing: Space.s3) {
            PersonFace(photo: chat.photo, name: chat.title, diameter: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(chat.title)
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
