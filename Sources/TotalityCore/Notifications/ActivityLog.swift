import CryptoKit
import Foundation
import Observation

/// The in-app list behind Home's bell and Social's heart: every alert the hub saw for the signed-in
/// account, whether it rang or not (it doesn't ring while Totality is open), plus reminders this phone
/// scheduled itself. Written on this phone from what modules fetched, kept in this app's container with
/// complete file protection, and never uploaded.
@MainActor
@Observable
public final class ActivityLog {
    public static let shared = ActivityLog()

    public struct Entry: Codable, Hashable, Sendable, Identifiable {
        public let id: String
        public let module: ModuleID
        /// The notification kind's key, such as "mention" or "like".
        public let kind: String
        public let title: String
        public let body: String
        public let target: NotificationTarget
        public let date: Date
        public var read: Bool
        /// The body came from something end-to-end encrypted. Nil for entries kept before this was written down.
        public let isPrivate: Bool?
        /// The username of the one person this is about. Nil when it isn't, and for older entries.
        public let person: String?

        public init(id: String, module: ModuleID, kind: String, title: String, body: String, target: NotificationTarget, date: Date,
                    read: Bool = false, isPrivate: Bool? = nil, person: String? = nil) {
            self.person = person
            self.id = id
            self.module = module
            self.kind = kind
            self.title = title
            self.body = body
            self.target = target
            self.date = date
            self.read = read
            self.isPrivate = isPrivate
        }

        /// What the list may show under the title: encrypted words follow "Show message text", as alerts do.
        public func shownBody(showsPrivateText: Bool) -> String {
            mayBePrivate && !showsPrivateText ? "" : body
        }

        /// An entry kept before `isPrivate` was written down counts as private if its kind can quote a Friends post.
        var mayBePrivate: Bool { isPrivate ?? [.messages, .social].contains(module) }

        /// Mentions get their own filter, whatever module they came from.
        public var isMention: Bool { kind == "mention" || kind.hasSuffix(".mention") }
    }

    /// Newest first.
    public private(set) var entries: [Entry] = []
    public private(set) var owner: String?

    /// Kinds that already have their own inbox (every chat message, every new email). They still ring;
    /// they'd only bury everything else here.
    public static let inboxOnly: Set<String> = ["messages.message", "mail.newMail"]

    /// How many entries are kept, and for how long.
    public static let limit = 400
    public static let keepFor: TimeInterval = 30 * 86_400

    @ObservationIgnored private let directory: URL?
    @ObservationIgnored private let clock: () -> Date

    public init(directory: URL? = ActivityLog.defaultDirectory, clock: @escaping () -> Date = Date.init) {
        self.directory = directory
        self.clock = clock
    }

    public nonisolated static var defaultDirectory: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("activity", isDirectory: true)
    }

    public func unreadCount(module: ModuleID? = nil) -> Int {
        entries.lazy.filter { !$0.read && (module == nil || $0.module == module) }.count
    }

    /// Loads the account's list. Another account's list is never shown.
    public func activate(owner: String) {
        guard self.owner != owner else { return }
        self.owner = owner
        entries = load(owner) ?? []
        prune()
    }

    /// Loads the account's list off the main thread so opening Activity doesn't block the UI.
    public func activateAsync(owner: String) async {
        guard self.owner != owner else { return }
        self.owner = owner
        let url = file(owner)
        let loaded: [Entry] = await Task.detached(priority: .userInitiated) {
            guard let url, let data = try? Data(contentsOf: url) else { return [] }
            return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
        }.value
        guard self.owner == owner else { return }
        entries = loaded
        prune()
    }

    public func reset() {
        owner = nil
        entries = []
    }

    /// Adds what a module found. The same id is added once; a later copy doesn't mark it unread again.
    /// With "Show message text" off, words from anything encrypted aren't written down at all.
    public func record(_ notes: [AppNotification], owner: String, keepsPrivateText: Bool = true) {
        guard owner == self.owner else { return }
        let known = Set(entries.map(\.id))
        let fresh = notes.filter {
            !known.contains($0.id) && !Self.inboxOnly.contains($0.kind.id) && ($0.target.owner == nil || $0.target.owner == owner)
        }
        guard !fresh.isEmpty else { return }
        entries.append(contentsOf: fresh.map {
            Entry(id: $0.id, module: $0.kind.module, kind: $0.kind.key, title: $0.title,
                  body: $0.isPrivate && !keepsPrivateText ? "" : $0.body, target: $0.target, date: $0.date, isPrivate: $0.isPrivate,
                  person: $0.person)
        })
        prune()
        save()
    }

    /// A reminder this phone scheduled itself (Tasks, Calendar, Health) that has gone off.
    public func recordDelivered(id: String, title: String, body: String, target: NotificationTarget, kind: String, date: Date, person: String? = nil) {
        guard let owner, target.owner == nil || target.owner == owner, !entries.contains(where: { $0.id == id }) else { return }
        entries.append(Entry(id: id, module: target.module, kind: kind, title: title, body: body, target: target, date: date, person: person))
        prune()
        save()
    }

    /// Retain the event ID for deduplication. An answered request now opens the person.
    public func resolveRequest(_ id: String, profile: NotificationTarget) {
        guard let index = entries.firstIndex(where: { $0.id == id }),
              entries[index].target.kind == "request", entries[index].module == profile.module,
              entries[index].target.item == profile.item, profile.kind == "profile", profile.owner == owner else { return }
        let old = entries[index]
        entries[index] = Entry(id: id, module: old.module, kind: old.kind, title: old.title,
                               body: old.body, target: profile, date: old.date, read: true, isPrivate: old.isPrivate, person: old.person)
        save()
    }

    public func markRead(_ id: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }), !entries[index].read else { return }
        entries[index].read = true
        save()
    }

    /// Marks all entries (or those in one module) read and returns the IDs that changed, for Undo (ACT-03).
    @discardableResult
    public func markAllRead(module: ModuleID? = nil) -> Set<String> {
        var changed: Set<String> = []
        for index in entries.indices where !entries[index].read && (module == nil || entries[index].module == module) {
            entries[index].read = true
            changed.insert(entries[index].id)
        }
        if !changed.isEmpty { save() }
        return changed
    }

    /// Restores the unread dot on entries previously marked read (ACT-03 Undo).
    public func restoreUnread(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        var changed = false
        for index in entries.indices where ids.contains(entries[index].id) && entries[index].read {
            entries[index].read = false
            changed = true
        }
        if changed { save() }
    }

    private func prune() {
        let cutoff = clock().addingTimeInterval(-Self.keepFor)
        entries = Array(entries.filter { $0.date >= cutoff }.sorted { $0.date > $1.date }.prefix(Self.limit))
    }

    // MARK: Storage

    private func file(_ owner: String) -> URL? {
        // The file name never carries the account ID itself.
        let digest = SHA256.hash(data: Data(("activity:" + owner).utf8)).map { String(format: "%02x", $0) }.joined()
        return directory?.appendingPathComponent(String(digest.prefix(32)) + ".json")
    }

    private func load(_ owner: String) -> [Entry]? {
        guard let url = file(owner), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode([Entry].self, from: data)
    }

    private func save() {
        guard let owner, let url = file(owner), let data = try? JSONEncoder().encode(entries) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        try? data.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try? data.write(to: url, options: .atomic)
        #endif
    }
}
