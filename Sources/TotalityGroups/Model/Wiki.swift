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

        var post: WikiPost {
            WikiPost(kind: .page, id: id, parent: parent, title: title, body: body, order: order)
        }

        var valid: Bool {
            ForumPost.label(author, limit: 255) && created.timeIntervalSince1970.isFinite && (try? post.encoded()) != nil
        }
    }

    private(set) var pages: [UUID: Page] = [:]
    private(set) var hasUnreadable = false
    private var removed = Set<UUID>()

    static func reading(_ history: SharedRoomHistory, adminsOnly: Bool = false) -> Self {
        var wiki = Self()
        guard history.isEncrypted else { return wiki }
        var levels: [String: Int] = [:]
        var snapshots = ContentSnapshot()
        for event in history.events {
            snapshots.step()
            switch event {
            case .roles(let current): levels = current
            case .unreadable: snapshots.unreadable()
            case .post(_, let sender, let date, let body):
                guard let role = GroupRole(level: levels[sender] ?? 0), role >= .member,
                      !adminsOnly || role.manages, let post = WikiPost.decode(body) else { continue }
                let id = post.id
                let controls = role.manages || wiki.pages[id]?.author == sender
                switch post.kind {
                case .page:
                    guard !wiki.removed.contains(id), let title = post.title, let text = post.body,
                          let order = post.order else { continue }
                    if wiki.pages[id] != nil {
                        // Even the maker moves through movePage. A stale edit can't undo a move.
                        wiki.pages[id]?.title = title
                        wiki.pages[id]?.body = text
                    } else {
                        wiki.pages[id] = Page(id: id, author: sender, created: date, parent: post.parent,
                                              title: title, body: text, order: order)
                    }
                case .movePage:
                    guard controls, let order = post.order else { continue }
                    wiki.pages[id]?.parent = post.parent
                    wiki.pages[id]?.order = order
                case .removePage:
                    guard controls else { continue }
                    wiki.removed.insert(id)
                    wiki.pages[id] = nil
                case .contentSnapshot:
                    guard role.manages, let data = snapshots.add(id: id, part: post.part, parts: post.parts,
                                                                chunk: post.chunk, sender: sender) else { continue }
                    guard let entries = try? JSONDecoder().decode([Page].self, from: data),
                          entries.allSatisfy(\.valid), Set(entries.map(\.id)).count == entries.count else {
                        snapshots.rejected()
                        continue
                    }
                    for entry in entries where !wiki.removed.contains(entry.id) {
                        if let known = wiki.pages[entry.id] {
                            guard entry.created < known.created else { continue }
                            wiki.pages[entry.id] = Page(id: entry.id, author: entry.author, created: entry.created,
                                                        parent: known.parent, title: known.title, body: known.body,
                                                        order: known.order)
                        } else {
                            wiki.pages[entry.id] = entry
                        }
                    }
                }
            }
        }
        wiki.hasUnreadable = snapshots.hasGap
        wiki.resolveParents()
        return wiki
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
                    if let last = path.last { pages[last]?.parent = nil }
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

    func snapshots() throws -> [String] { try ContentSnapshot.parts(Array(pages.values)) }
}
