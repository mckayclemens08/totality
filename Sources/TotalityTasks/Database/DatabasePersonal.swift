import Foundation

/// One person's own side of a database: the views saved only for them, the view it was last on, and the table
/// columns they hid. Kept sealed with the database rules and synced the same way, never in the database's room.
public struct DatabasePersonal: Codable, Equatable, Sendable {
    public struct Saved: Codable, Equatable, Sendable {
        /// Nil once deleted, so a device that still has it doesn't bring it back.
        public var view: DBView?
        public var added: Date
        public var at: Date
    }

    public struct Place: Codable, Equatable, Sendable {
        public var current: DBView
        public var savedID: UUID?
        /// It was seen as an editor, so it isn't shown again to someone who no longer is one.
        public var asEditor: Bool
        /// It had been changed from the saved view it came from.
        public var edited: Bool
        public var at: Date
    }

    public struct Hidden: Codable, Equatable, Sendable {
        public var columns: [String]
        public var at: Date
    }

    public var saved: [String: Saved] = [:]
    public var last: Place?
    public var hidden: Hidden?

    public init() {}

    public var views: [DBView] {
        saved.values.compactMap { entry in entry.view.map { (entry.added, $0) } }
            .sorted { ($0.0, $0.1.id.uuidString) < ($1.0, $1.1.id.uuidString) }.map(\.1)
    }

    public mutating func keep(views: [DBView], now: Date = Date()) {
        for (index, view) in views.enumerated() where saved[view.id.uuidString]?.view != view {
            let added = saved[view.id.uuidString]?.added ?? now.addingTimeInterval(Double(index) / 1000)
            saved[view.id.uuidString] = Saved(view: view, added: added, at: now)
        }
        let kept = Set(views.map(\.id.uuidString))
        for (id, entry) in saved where entry.view != nil && !kept.contains(id) {
            saved[id] = Saved(view: nil, added: entry.added, at: now)
        }
    }

    public static func merged(_ one: DatabasePersonal, _ other: DatabasePersonal) -> DatabasePersonal {
        var out = one
        out.saved = one.saved.merging(other.saved) { a, b in
            a.at != b.at ? (a.at > b.at ? a : b) : (a.view == nil ? a : b)
        }
        if let last = other.last, last.at > (one.last?.at ?? .distantPast) { out.last = last }
        if let hidden = other.hidden, hidden.at > (one.hidden?.at ?? .distantPast) { out.hidden = hidden }
        return out
    }

    // MARK: Views kept in plain settings by earlier versions

    private static func key(_ docID: UUID, account: String) -> String { "database.views.\(account).\(docID.uuidString)" }

    private static func decode(_ data: Data?) -> [DBView] {
        data.flatMap { try? JSONDecoder().decode([DBView].self, from: $0) } ?? []
    }

    /// The sealed copy with any old plain views added, for showing at once. Views saved before accounts were in
    /// the key go to the first account that opens the database. Nothing is cleared here.
    static func load(_ docID: UUID, account: String?, book: DatabaseRulesBook?, defaults: UserDefaults = .standard) -> DatabasePersonal {
        guard let account, !account.isEmpty else { return DatabasePersonal() }
        let key = key(docID, account: account)
        let legacy = "database.views.\(docID.uuidString)"
        if let old = defaults.data(forKey: legacy) {
            if defaults.data(forKey: key) == nil { defaults.set(old, forKey: key) }
            defaults.removeObject(forKey: legacy)
        }
        var mine = book?.peek(docID) ?? DatabasePersonal()
        for (index, view) in decode(defaults.data(forKey: key)).prefix(DBLimits.views).enumerated()
        where mine.saved[view.id.uuidString] == nil {
            let added = Date(timeIntervalSince1970: Double(index))
            mine.saved[view.id.uuidString] = Saved(view: view, added: added, at: added)
        }
        return mine
    }

    /// Moves every database's old plain views of this account into the sealed store. A plain copy is removed
    /// only once its sealed one is written.
    public static func moveOld(into book: DatabaseRulesBook, account: String?, defaults: UserDefaults = .standard) async {
        guard let account, !account.isEmpty else { return }
        let prefix = "database.views.\(account)."
        for name in defaults.dictionaryRepresentation().keys where name.hasPrefix(prefix) {
            guard let docID = UUID(uuidString: String(name.dropFirst(prefix.count))), let data = defaults.data(forKey: name),
                  (try? JSONDecoder().decode([DBView].self, from: data)) != nil else { continue }
            let mine = load(docID, account: account, book: book, defaults: defaults)
            do {
                try await book.keep(docID, mine)
                defaults.removeObject(forKey: name)
            } catch {}
        }
    }
}
