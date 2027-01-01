import Foundation
import TotalityCore

struct WikiPost: Codable, Equatable, Sendable {
    enum Kind: String, Codable { case page, movePage, removePage, contentSnapshot }
    var v = 1
    var kind: Kind
    var id: UUID
    var parent: UUID?
    var title: String?
    var body: String?
    var order: Int?
    var part: Int?
    var parts: Int?
    var chunk: Data?
    var accessMove: Bool?
    var maker: String?

    private var limit: Int { kind == .contentSnapshot ? 24_000 : 64_000 }

    var valid: Bool {
        guard v == 1, (body?.count ?? 0) <= 20_000 else { return false }
        if let title, !ForumPost.label(title, limit: 120) { return false }
        switch kind {
        case .page:
            return title != nil && body != nil && order != nil
        case .movePage: return order != nil
        case .removePage: return true
        case .contentSnapshot:
            guard let part, let parts, let chunk else { return false }
            return part > 0 && part <= parts && !chunk.isEmpty
        }
    }

    func encoded() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let data = try encoder.encode(self)
        guard valid, data.count <= limit else { throw SharedRoomError.failed("Check the page title and length.") }
        return String(decoding: data, as: UTF8.self)
    }

    static func decode(_ body: String) -> Self? {
        guard body.utf8.count <= 64_000,
              let post = try? JSONDecoder().decode(Self.self, from: Data(body.utf8)),
              body.utf8.count <= post.limit, post.valid else { return nil }
        return post
    }
}

struct Wiki: Sendable {
    struct Page: Codable, Equatable, Identifiable, Sendable {
        let id: UUID
        let author: String
        let created: Date
        var parent: UUID?
        var title: String
        var body: String
        var order: Int
        // Keep the parent across a stay in a room where it isn't visible.
        var missingParent: UUID?

        var post: WikiPost {
            WikiPost(kind: .page, id: id, parent: parent ?? missingParent, title: title, body: body, order: order)
        }

        var valid: Bool {
            ForumPost.label(author, limit: 255) && created.timeIntervalSince1970.isFinite && (try? post.encoded()) != nil
        }
    }

    private(set) var pages: [UUID: Page] = [:]
    private(set) var events: [UUID: [String]] = [:]
    private(set) var hasUnreadable = false
    private(set) var removed = Set<UUID>()

    init() {}

    /// Pages this device saved earlier, for showing.
    init(saved: [Page]) {
        for page in saved { pages[page.id] = page }
    }

    static func reading(_ history: SharedRoomHistory, adminsOnly: Bool = false) -> Self {
        var wiki = Self()
        guard history.isEncrypted else { return wiki }
        var levels: [String: Int] = [:]
        var snapshots = ContentSnapshot()
        // The first visible page may be an edit. Wait for earlier snapshot authorship
        // before authorizing controls, keeping their original order and sender privileges.
        var pending: [(post: WikiPost, sender: String, admin: Bool)] = []
        for event in history.events {
            snapshots.step()
            switch event {
            case .roles(let current): levels = current
            case .unreadable: snapshots.unreadable()
            case .post(let event, let sender, let date, let body):
                guard let role = GroupRole(level: levels[sender] ?? 0), role >= .member,
                      !adminsOnly || role.manages, let post = WikiPost.decode(body) else { continue }
                let id = post.id
                switch post.kind {
                case .page:
                    guard let title = post.title, let text = post.body,
                          let order = post.order else { continue }
                    wiki.events[id, default: []].append(event)
                    if wiki.pages[id] != nil {
                        // Even the maker moves through movePage. A stale edit can't undo a move.
                        wiki.pages[id]?.title = title
                        wiki.pages[id]?.body = text
                    } else {
                        // Only an admin's access copy can name another maker on creation.
                        var author = sender
                        if role.manages, post.accessMove == true, let maker = post.maker,
                           ForumPost.label(maker, limit: 255) { author = maker }
                        wiki.pages[id] = Page(id: id, author: author, created: date, parent: post.parent,
                                              title: title, body: text, order: order)
                    }
                case .movePage, .removePage:
                    pending.append((post, sender, role.manages))
                case .contentSnapshot:
                    guard role.manages, let data = snapshots.add(id: id, part: post.part, parts: post.parts,
                                                                chunk: post.chunk, sender: sender, event: event) else { continue }
                    guard let entries = try? JSONDecoder().decode([Page].self, from: data),
                          entries.allSatisfy(\.valid), Set(entries.map(\.id)).count == entries.count else {
                        snapshots.rejected()
                        continue
                    }
                    for entry in entries {
                        if let known = wiki.pages[entry.id] {
                            guard entry.created < known.created else { continue }
                            wiki.pages[entry.id] = Page(id: entry.id, author: entry.author, created: entry.created,
                                                        parent: known.parent, title: known.title, body: known.body,
                                                        order: known.order, missingParent: known.missingParent)
                        } else {
                            wiki.events[entry.id] = snapshots.completedEvents
                            wiki.pages[entry.id] = entry
                        }
                    }
                }
            }
        }
        for (post, sender, admin) in pending {
            let id = post.id
            guard admin || wiki.pages[id]?.author == sender else { continue }
            if post.kind == .removePage {
                wiki.removed.insert(id)
                wiki.pages[id] = nil
            } else if let order = post.order, wiki.canMove(id, under: post.parent) {
                wiki.pages[id]?.parent = post.parent
                wiki.pages[id]?.missingParent = nil
                wiki.pages[id]?.order = order
            }
        }
        wiki.hasUnreadable = snapshots.hasGap
        wiki.resolveParents()
        return wiki
    }

    func canMove(_ id: UUID, under parent: UUID?) -> Bool {
        var seen: Set<UUID> = [id]
        var cursor = parent
        while let next = cursor {
            guard seen.insert(next).inserted else { return false }
            cursor = pages[next]?.parent
        }
        return true
    }

    // Resolve after replay, so parents can arrive after their children. Walk iteratively even for deep trees.
    private mutating func resolveParents() {
        var done = Set<UUID>()
        for start in Array(pages.keys) where !done.contains(start) {
            var path: [UUID] = []
            var seen = Set<UUID>()
            var cursor: UUID? = start
            while let id = cursor, !done.contains(id) {
                guard let page = pages[id] else {
                    if let last = path.last {
                        pages[last]?.missingParent = id
                        pages[last]?.parent = nil
                    }
                    break
                }
                guard seen.insert(id).inserted else {
                    for node in path.drop(while: { $0 != id }) { pages[node]?.parent = nil }
                    break
                }
                path.append(id)
                cursor = page.parent
            }
            done.formUnion(path)
        }
    }

    struct Row: Identifiable {
        let page: Page
        let depth: Int
        var id: UUID { page.id }
    }

    var tree: [Row] {
        let ordered = pages.values.sorted { ($0.order, $0.id.uuidString) < ($1.order, $1.id.uuidString) }
        let children = Dictionary(grouping: ordered, by: \.parent)
        var stack = (children[nil] ?? []).reversed().map { Row(page: $0, depth: 0) }
        var rows: [Row] = []
        while let row = stack.popLast() {
            rows.append(row)
            for child in (children[row.id] ?? []).reversed() {
                stack.append(Row(page: child, depth: row.depth + 1))
            }
        }
        return rows
    }

    func snapshots(following links: HandoverLinks? = nil) throws -> [String] {
        try ContentSnapshot.parts(Array(pages.values), following: links)
    }
}
