import Foundation

public struct ArticleDraft: Codable, Sendable, Equatable, Hashable {
    public var subtitle = ""
    public var tags = ""
    public var cover: Data?
    public var publicationID: UUID?
    public var audience: ArticleAudience?
    /// The group it's published as, or nil for yourself. Drafts from before groups could publish have none.
    public var group: ArticleGroup?

    public init() {}

    public var normalizedTags: [String]? {
        let words = tags.lowercased().split { $0.isWhitespace || $0 == "," }
        var unique: [String] = []
        for word in words {
            let tag = String(word.hasPrefix("#") ? word.dropFirst() : word[...])
            guard tag.wholeMatch(of: /[a-z0-9_]{1,30}/) != nil else { return nil }
            if !unique.contains(tag) { unique.append(tag) }
        }
        return unique.count <= 10 ? unique : nil
    }
}

public enum ArticleAudience: String, Codable, Sendable, CaseIterable, Identifiable {
    case everyone = "public"
    case friends
    case closeFriends = "close_friends"

    public var id: Self { self }

    public var name: String {
        switch self {
        case .everyone: "Public"
        case .friends: "Friends"
        case .closeFriends: "Close friends"
        }
    }

    public var disclosure: String {
        switch self {
        case .everyone: "Anyone can read it. Not encrypted."
        case .friends: "Only friends. End-to-end encrypted."
        case .closeFriends: "Only close friends. End-to-end encrypted."
        }
    }
}

public struct ArticleSubmission: Sendable {
    public let title: String
    public let markdown: String
    public let draft: ArticleDraft
    public let audience: ArticleAudience

    public init(title: String, markdown: String, draft: ArticleDraft, audience: ArticleAudience) {
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.markdown = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        self.draft = draft
        self.audience = audience
    }

    public var problem: String? {
        if title.isEmpty || title.count > 150 { return "Use a title of 1 to 150 characters." }
        // The editor's placeholder heading isn't a title (walkthrough 2026-12-13 published one named "Title").
        if ["title", "untitled"].contains(title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) {
            return "Give your article a title before publishing."
        }
        if draft.subtitle.count > 280 { return "Use a subtitle of at most 280 characters." }
        if markdown.isEmpty { return "Write something before publishing." }
        if markdown.utf8.count > 160_000 || markdown.split(whereSeparator: \.isWhitespace).count > 20_000 {
            return "Articles can contain up to 20,000 words and 160 KB of Markdown."
        }
        // Friends and close friends belong to a person, so a group's article is always public.
        if draft.group != nil, audience != .everyone { return "A group’s article is public." }
        if draft.normalizedTags == nil { return "Use up to 10 tags with letters, digits or underscores." }
        return nil
    }
}

public struct ArticleInboxItem: Decodable, Identifiable, Sendable {
    public let id: UUID
    public let handle: String
    public let title: String
    public let subtitle: String
    public let excerpt: String
    public let publishedAt: String
    /// The group it was published as. The writer's username still shows.
    public let groupName: String?
}
