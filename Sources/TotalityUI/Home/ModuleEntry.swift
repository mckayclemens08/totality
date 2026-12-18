import TotalityCore

/// How a module appears on the home screen.
public struct ModuleEntry: Identifiable, Sendable, Equatable {
    public let id: ModuleID
    public let name: String
    public let systemImage: String
    /// One line on what it's for, shown when adding it back to Home.
    public let summary: String
    /// What of the person's stays put when it's removed, like "Your photos".
    public let keeps: String

    public init(id: ModuleID, name: String, systemImage: String, summary: String = "", keeps: String = "What's in it") {
        self.id = id
        self.name = name
        self.systemImage = systemImage
        self.summary = summary
        self.keeps = keeps
    }

    // SF Symbols stand in until the owner decides SF Symbols vs Lucide (proposal §11-E). The order
    // is a placeholder too.
    /// Home's tiles: every module but Groups, which lives in the pill row at the top of Home instead
    /// (owner, 2026-12-18: the Groups tile is redundant). Saved layouts drop its tile on their own.
    public static var onHome: [ModuleEntry] { all.filter { $0.id != .groups } }

    public static let all: [ModuleEntry] = [
        .init(id: .messages, name: "Messages", systemImage: "bubble.left",
              summary: "End-to-end encrypted chats and groups.", keeps: "Your chats"),
        .init(id: .groups, name: "Groups", systemImage: "person.3",
              summary: "Group channels and unread messages.", keeps: "Your groups"),
        .init(id: .reader, name: "Reader", systemImage: "book",
              summary: "Your files, notes and docs, with Listen.", keeps: "Your files and notes"),
        .init(id: .calendar, name: "Calendar", systemImage: "calendar",
              summary: "Events and reminders.", keeps: "Your events"),
        .init(id: .tasks, name: "Tasks", systemImage: "checklist",
              summary: "To-dos, lists and deadlines.", keeps: "Your tasks"),
        .init(id: .ai, name: "Ask Totality", systemImage: "sparkles",
              summary: "Runs on this iPhone and sees only what you allow.", keeps: "Your grants and activity"),
        .init(id: .player, name: "Music", systemImage: "music.note",
              summary: "Your music and podcasts.", keeps: "Your music"),
        .init(id: .mail, name: "Mail", systemImage: "envelope",
              summary: "Your Totality address and any others you add.", keeps: "Your mail"),
        .init(id: .photos, name: "Photos", systemImage: "photo.on.rectangle",
              summary: "Photos and videos, sealed before they upload.", keeps: "Your photos"),
        // Money is off for now (owner, 2026-12-13: "can we remove the money module? for now at least").
        // Its ID stays in ModuleID so it can come back and old saved layouts still read.
        .init(id: .social, name: "Social", systemImage: "person.2",
              summary: "Posts from people you follow.", keeps: "Your posts"),
        .init(id: .web, name: "Web", systemImage: "globe",
              summary: "Private web search and bookmarks.", keeps: "Your bookmarks"),
        .init(id: .weather, name: "Weather", systemImage: "cloud.sun",
              summary: "The forecast where you are and in places you save.", keeps: "Your places"),
        .init(id: .clock, name: "Clock", systemImage: "alarm",
              summary: "World clock, alarms, timers and a stopwatch.", keeps: "Your cities, presets and alarms"),
        // Contacts and Calls are one module, People (owner, 2026-12-04). Calls keeps its ID for routes.
        .init(id: .contacts, name: "People", systemImage: "person.crop.circle",
              summary: "Your address book, end-to-end encrypted, and voice calls.", keeps: "Your contacts"),
        .init(id: .hiking, name: "Hiking", systemImage: "figure.hiking",
              summary: "Trails nearby, and hikes recorded on this iPhone.", keeps: "Your hikes"),
        .init(id: .news, name: "News", systemImage: "newspaper",
              summary: "Headlines, topics, and your reading list.", keeps: "Your feeds and saved articles"),
        .init(id: .health, name: "Health", systemImage: "heart",
              summary: "Apple Health's numbers, your goals, food and training.", keeps: "Your goals"),
    ]
}
