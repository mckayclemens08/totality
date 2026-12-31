import Foundation
import TotalityCore

/// One post in a database's doc room. Group docs check the sender's level, the doc ID and gaps before a
/// post reaches here (`GroupDocReplay`); this checks the shape and limits.
public struct DatabasePost: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// The opening post, from whoever made the database (Admin level).
        case doc
        /// Everything at once, for people who joined after the start of the room.
        case snapshot
        /// Title and properties.
        case dbSchema
        case dbRow, dbRemoveRow, dbView, dbRemoveView
        /// More rows after a snapshot: a large database's copy is split to fit Matrix's event size.
        case dbRows
        /// A members-only form, made or changed by an editor.
        case dbForm
        /// One response to a form, from anyone who can comment. It becomes a row.
        case dbResponse
    }

    /// Matrix refuses events over 64 KiB, and encryption adds to the size; every post stays under this.
    public static let maxBytes = 56_000

    public var v = 1
    public var kind: Kind
    public var docID: UUID
    public var schema: DBSchema?
    public var rows: [DBRow]?
    public var row: DBRow?
    public var rowID: UUID?
    public var view: DBView?
    public var viewID: UUID?
    /// A form (dbForm), or every form (snapshot).
    public var form: DBForm?
    public var forms: [DBForm]?
    /// A response: which form, and the values given, by property ID. The row ID is `rowID`.
    public var formID: UUID?
    public var values: [String: String]?
    /// Which form made each response row and who sent it, in a snapshot, so late joiners see it too.
    public var responders: [String: DBResponseMark]?
    /// Set on the rows that follow a snapshot. They're part of the same copy, not a change anyone made.
    public var copied: Bool?
    /// Which part of the copy this is, when it takes more than one post.
    public var copy: CopyPart?
    /// Set when the rows are changes to ones that exist, so one deleted meanwhile stays deleted.
    public var editsOnly: Bool?
    /// The cells this post changes, by row ID. Only these are laid over a row that exists, so two people editing
    /// different cells both keep theirs. An older app ignores it and takes the whole row.
    public var changed: [String: [String]]?

    public init(kind: Kind, docID: UUID, schema: DBSchema? = nil, rows: [DBRow]? = nil, row: DBRow? = nil,
                rowID: UUID? = nil, view: DBView? = nil, viewID: UUID? = nil, form: DBForm? = nil,
                forms: [DBForm]? = nil, formID: UUID? = nil, values: [String: String]? = nil,
                responders: [String: DBResponseMark]? = nil) {
        self.form = form
        self.forms = forms
        self.formID = formID
        self.values = values
        self.responders = responders
        self.kind = kind
        self.docID = docID
        self.schema = schema
        self.rows = rows
        self.row = row
        self.rowID = rowID
        self.view = view
        self.viewID = viewID
    }

    public func encoded() throws -> String {
        guard isValid else { throw SharedRoomError.failed("That’s too long to save. Shorten it and try again.") }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(self)
        guard data.count <= Self.maxBytes else { throw SharedRoomError.failed("That’s too long to save. Shorten it and try again.") }
        return String(decoding: data, as: UTF8.self)
    }

    public static func decode(_ body: String) -> DatabasePost? {
        guard body.utf8.count <= maxBytes,
              let post = try? JSONDecoder().decode(Self.self, from: Data(body.utf8)),
              post.v == 1, post.isValid else { return nil }
        return post
    }

    var isValid: Bool {
        guard (changed?.count ?? 0) <= DBLimits.rows else { return false }
        switch kind {
        case .doc, .dbSchema: return schema.map(Self.valid) ?? false
        case .snapshot:
            guard let schema, Self.valid(schema), let rows, rows.count <= DBLimits.rows,
                  (forms?.count ?? 0) <= DBForm.maxForms, (forms ?? []).allSatisfy({ $0.isValid(in: schema) }),
                  (responders?.count ?? 0) <= DBLimits.rows else { return false }
            return rows.allSatisfy(Self.valid)
        case .dbRow: return row.map(Self.valid) ?? false
        case .dbRows:
            guard let rows, !rows.isEmpty, rows.count <= DBLimits.rows else { return false }
            return rows.allSatisfy(Self.valid)
        case .dbRemoveRow: return rowID != nil
        case .dbView: return view.map(Self.valid) ?? false
        case .dbRemoveView: return viewID != nil
        case .dbForm: return form?.isValid(in: nil) ?? false
        case .dbResponse:
            guard rowID != nil, formID != nil, let values, values.count <= DBLimits.properties,
                  values.values.reduce(0, { $0 + $1.count }) <= DBLimits.rowText else { return false }
            return values.allSatisfy { UUID(uuidString: $0.key) != nil && $0.value.count <= DBLimits.value }
        }
    }

    static func valid(_ schema: DBSchema) -> Bool {
        let ids = schema.properties.map(\.id)
        return !schema.title.isEmpty && schema.title.count <= DBLimits.name
            && schema.properties.count <= DBLimits.properties && Set(ids).count == ids.count
            && schema.properties.allSatisfy { !$0.name.isEmpty && $0.name.count <= DBLimits.name && $0.options.count <= DBLimits.options
                && Set($0.options).count == $0.options.count
                && $0.options.allSatisfy { !$0.isEmpty && $0.count <= DBLimits.name } }
            && schema.views.count <= DBLimits.views && schema.views.allSatisfy(valid)
    }

    static func valid(_ row: DBRow) -> Bool {
        row.order.isFinite && row.values.count <= DBLimits.properties
            && row.values.values.reduce(0) { $0 + $1.count } <= DBLimits.rowText
            && row.values.allSatisfy { UUID(uuidString: $0.key) != nil && $0.value.count <= DBLimits.value }
    }

    static func valid(_ view: DBView) -> Bool {
        !view.name.isEmpty && view.name.count <= DBLimits.name && view.filters.count <= DBLimits.filters
            && view.filters.allSatisfy { $0.value.count <= DBLimits.value }
    }
}

/// A database as its room's history says: the latest of each row and view, in the order posts arrived.
public struct DatabaseState: Equatable, Sendable {
    public var docID: UUID?
    public var schema: DBSchema?
    public var rows: [DBRow] = []
    public var members: [SharedRoomMember] = []
    public var forms: [DBForm] = []
    /// Who sent each row that came from a form, by row ID.
    public var responders: [UUID: DBResponseMark] = [:]
    /// Posts this device could read but that didn't fit, such as one too large.
    public var refused = 0

    public var isComplete: Bool { schema != nil }
    public var title: String { schema?.title ?? "Database" }

    public static func build(history: SharedRoomHistory) -> DatabaseState {
        var state = DatabaseState()
        state.members = history.members.filter { !$0.isInvited }
        var rows: [UUID: DBRow] = [:]
        var order: [UUID] = []
        // A copy is for someone with a gap. For anyone who has read everything it holds nothing new, and one that
        // stopped halfway, or was read a moment ago, would take away rows they have.
        var hasGap = !history.reachedStart
        var refusedBefore = 0
        var copies = CopyTracker()
        // Copies still arriving, put together to one side: until every part is here, what's shown doesn't change.
        // Each keeps what people posted since it was started, which goes on top of it.
        struct Arriving {
            let first: DatabasePost
            var rows: [DBRow]
            var since: [(post: DatabasePost, sender: String)] = []
        }
        var arriving: [UUID: Arriving] = [:]
        // A copy from before copies had IDs has no way to say it's whole. What it doesn't cover: rows since changed.
        var untracked: Set<UUID>?

        func add(_ row: DBRow) {
            if rows[row.id] == nil {
                guard order.count < DBLimits.rows else { state.refused += 1; return }
                order.append(row.id)
            }
            rows[row.id] = row
        }

        func start(from copy: DatabasePost, rows copied: [DBRow]) {
            state.docID = copy.docID
            state.schema = copy.schema
            state.forms = copy.forms ?? []
            // Two spellings of one ID mustn't crash the replay: the first one counts.
            state.responders = Dictionary((copy.responders ?? [:]).compactMap { key, value in
                UUID(uuidString: key).map { ($0, value) }
            }, uniquingKeysWith: { first, _ in first })
            rows = [:]
            order = []
            copied.forEach(add)
        }

        func apply(_ post: DatabasePost, sender: String) {
            switch post.kind {
            case .snapshot: return
            case .doc:
                // A database is opened once. A second opening, from two phones starting it together, says nothing new.
                guard state.schema == nil else { return }
                state.docID = post.docID
                state.schema = post.schema
            case .dbSchema:
                guard var schema = state.schema, let next = post.schema else { return }
                schema.title = next.title
                schema.properties = next.properties
                state.schema = schema
            case .dbRow, .dbRows:
                guard state.schema != nil else { return }
                for sent in post.row.map({ [$0] }) ?? post.rows ?? [] {
                    var row = sent
                    // Public imports use an editor-only row post. A retry must never overwrite later edits.
                    if post.kind == .dbRow, let formID = post.formID {
                        guard rows[row.id] == nil, order.count < DBLimits.rows,
                              state.forms.contains(where: { $0.id == formID }) else { continue }
                        state.responders[row.id] = DBResponseMark(form: formID, by: sender)
                    }
                    // Changed after someone deleted it.
                    if post.editsOnly == true, rows[row.id] == nil { continue }
                    if let cells = post.changed?[row.id.uuidString], var now = rows[row.id] {
                        for key in cells { now.values[key] = row.values[key] }
                        guard DatabasePost.valid(now) else { state.refused += 1; continue }
                        row = now
                    }
                    add(row)
                }
            case .dbRemoveRow:
                guard let id = post.rowID else { return }
                rows[id] = nil
                order.removeAll { $0 == id }
            case .dbView:
                guard var schema = state.schema, let view = post.view else { return }
                if let index = schema.views.firstIndex(where: { $0.id == view.id }) {
                    schema.views[index] = view
                } else if schema.views.count < DBLimits.views {
                    schema.views.append(view)
                }
                state.schema = schema
            case .dbRemoveView:
                guard var schema = state.schema, let id = post.viewID else { return }
                schema.views.removeAll { $0.id == id }
                state.schema = schema
            case .dbForm:
                guard let schema = state.schema, let form = post.form, form.isValid(in: schema) else { state.refused += 1; return }
                if let index = state.forms.firstIndex(where: { $0.id == form.id }) {
                    state.forms[index] = form
                } else if state.forms.count < DBForm.maxForms {
                    state.forms.append(form)
                }
            case .dbResponse:
                // A response adds a new row only: it can't change or replace one that exists.
                guard let schema = state.schema, let id = post.rowID, rows[id] == nil,
                      let form = state.forms.first(where: { $0.id == post.formID }), form.accepting,
                      order.count < DBLimits.rows,
                      let row = form.row(from: post.values ?? [:], id: id, order: Double(order.count + 1), schema: schema) else {
                    state.refused += 1
                    return
                }
                var placed = row
                placed.order = (rows.values.map(\.order).max() ?? 0) + 1
                order.append(id)
                rows[id] = placed
                // A post this device applies locally has no sender yet; the room's copy fills it in.
                if !sender.isEmpty { state.responders[id] = DBResponseMark(form: form.id, by: sender) }
            }
        }
        for event in history.events {
            if case .unreadable = event {
                hasGap = true
                copies.sawUnreadable()
            }
            guard case .post(_, let sender, _, let body) = event,
                  body.contains("\"docID\"") else { continue }
            guard let post = DatabasePost.decode(body) else {
                if body.contains("\"kind\":\"db") || body.contains("\"schema\"") { state.refused += 1 }
                continue
            }
            if let docID = state.docID, post.docID != docID { state.refused += 1; continue }
            if post.kind == .snapshot {
                untracked = nil
                if state.schema != nil, !hasGap, state.refused == refusedBefore { continue }
                guard let part = post.copy else {
                    start(from: post, rows: post.rows ?? [])
                    untracked = []
                    hasGap = false
                    refusedBefore = state.refused
                    continue
                }
                // The first part again says nothing new.
                guard copies.accepts(part) else { continue }
                if arriving[part.id] == nil { arriving[part.id] = Arriving(first: post, rows: post.rows ?? []) }
            } else if post.copied == true {
                guard let part = post.copy else {
                    for row in post.rows ?? [] where untracked?.contains(row.id) == false { add(row) }
                    continue
                }
                guard arriving[part.id] != nil, copies.accepts(part) else { continue }
                arriving[part.id]?.rows += post.rows ?? []
            } else {
                for id in arriving.keys { arriving[id]?.since.append((post, sender)) }
                if untracked != nil { untracked?.formUnion([post.row?.id, post.rowID].compactMap { $0 } + (post.rows ?? []).map(\.id)) }
                apply(post, sender: sender)
                continue
            }
            guard let part = post.copy else { continue }
            let progress = copies.take(part)
            guard progress != .partial, let copy = arriving.removeValue(forKey: part.id) else { continue }
            let refused = state.refused
            start(from: copy.first, rows: copy.rows)
            let unfit = state.refused - refused
            for later in copy.since { apply(later.post, sender: later.sender) }
            // What was posted since has been counted once already.
            state.refused = refused + unfit
            if progress == .whole {
                hasGap = false
                refusedBefore = state.refused
                // One that was started for the same gap has nothing to add.
                arriving = [:]
            }
        }
        state.rows = order.compactMap { rows[$0] }
        return state
    }

    /// Applies a post this device just sent, so the screen changes before the room echoes it back.
    public mutating func apply(_ post: DatabasePost) {
        var history = rows.map { DatabasePost(kind: .dbRow, docID: docID ?? post.docID, row: $0) }
        if let schema { history.insert(DatabasePost(kind: .doc, docID: docID ?? post.docID, schema: schema), at: 0) }
        history.insert(contentsOf: forms.map { DatabasePost(kind: .dbForm, docID: docID ?? post.docID, form: $0) },
                       at: schema == nil ? 0 : 1)
        history.append(post)
        let events = history.enumerated().compactMap { index, post in
            (try? post.encoded()).map { SharedRoomEvent.post(id: "local\(index)", sender: "", date: Date(), body: $0) }
        }
        let keptMembers = members
        let keptResponders = responders
        self = Self.build(history: SharedRoomHistory(events: events, members: [], isEncrypted: true))
        members = keptMembers
        responders.merge(keptResponders) { new, _ in new }
    }

    /// Everything, for people who join later: a snapshot with the schema and as many rows as fit, then the rest
    /// in `dbRows` posts, each under the event size limit. Each row is measured once.
    public func snapshot() -> [DatabasePost] {
        guard let docID, let schema else { return [] }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        // The first post also carries the forms and every responder, so count them all up front.
        let allResponders = Dictionary(responders.map { ($0.key.uuidString, $0.value) }, uniquingKeysWith: { first, _ in first })
        let envelope = (try? encoder.encode(DatabasePost(kind: .snapshot, docID: docID, schema: schema, rows: [],
                                                          forms: forms.isEmpty ? nil : forms,
                                                          responders: allResponders.isEmpty ? nil : allResponders)).count)
            ?? DatabasePost.maxBytes
        // Room for the envelope of a dbRows post and a little to spare.
        let budget = DatabasePost.maxBytes - 512
        var posts: [DatabasePost] = []
        var chunk: [DBRow] = []
        var used = envelope
        func flush() {
            posts.append(posts.isEmpty
                ? DatabasePost(kind: .snapshot, docID: docID, schema: schema, rows: chunk,
                               forms: forms.isEmpty ? nil : forms,
                               responders: chunkResponders(chunk))
                : Self.copied(DatabasePost(kind: .dbRows, docID: docID, rows: chunk)))
            chunk = []
            used = 200
        }
        for row in rows {
            guard DatabasePost.valid(row), let size = try? encoder.encode(row).count, size + 200 <= budget else { continue }
            if used + size + 1 > budget { flush() }
            chunk.append(row)
            used += size + 1
        }
        if !chunk.isEmpty || posts.isEmpty { flush() }
        if posts.count > 1 {
            let id = UUID()
            for index in posts.indices { posts[index].copy = CopyPart(id: id, part: index + 1, of: posts.count) }
        }
        return posts
    }

    private static func copied(_ post: DatabasePost) -> DatabasePost {
        var post = post
        post.copied = true
        return post
    }

    /// Responders for the rows in a snapshot's first post. Later `dbRows` posts carry none, so late joiners
    /// see "Submitted by" only for rows in the first part.
    private func chunkResponders(_ chunk: [DBRow]) -> [String: DBResponseMark]? {
        let found = chunk.compactMap { row in responders[row.id].map { (row.id.uuidString, $0) } }
        return found.isEmpty ? nil : Dictionary(found, uniquingKeysWith: { first, _ in first })
    }

    /// Responses each form has made.
    public func responseCount(_ form: DBForm) -> Int {
        rows.filter { responders[$0.id]?.form == form.id }.count
    }

    /// The next row's place at the end.
    public var nextOrder: Double { (rows.map(\.order).max() ?? 0) + 1 }

    static let publishWarning = "Anyone with the link can read the published page, which shows your username. Public content is not encrypted. Every row goes public as it is now. People columns stay private."

    /// The text of the public page: each row's name, then its other values. Who is assigned is left out.
    public func publicText() -> String {
        guard let schema else { return "" }
        let name = schema.titleProperty
        let others = schema.properties.filter { $0.id != name?.id && $0.kind != .person }
        return rows.map { row in
            var lines = [name.flatMap { row.value($0) } ?? "Untitled"]
            for property in others {
                guard let value = row.value(property) else { continue }
                lines.append("\(property.name): \(property.kind == .checkbox ? "Yes" : value)")
            }
            return lines.joined(separator: "\n")
        }
        .joined(separator: "\n\n")
    }

    /// Comma-separated values, for Export: one column per property, one line per row.
    public func csv() -> String {
        guard let schema else { return "" }
        func cell(_ text: String) -> String {
            // Spreadsheet apps run a cell that starts with these as a formula.
            var text = text
            if let first = text.first, "=+-@\t\r".contains(first) { text = "'" + text }
            return text.contains(where: { ",\"\n\r".contains($0) }) ? "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : text
        }
        var lines = [schema.properties.map { cell($0.name) }.joined(separator: ",")]
        for row in rows {
            lines.append(schema.properties.map { cell(row.value($0) ?? "") }.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

/// Which form made a response row, and who sent it (from the room, never from the post).
public struct DBResponseMark: Codable, Equatable, Sendable {
    public var form: UUID
    public var by: String

    public init(form: UUID, by: String) {
        self.form = form
        self.by = by
    }
}
