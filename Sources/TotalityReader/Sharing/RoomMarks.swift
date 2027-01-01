import Foundation
import TotalityCore

/// One post about a mark on a shared or group doc's words.
struct RoomMarkPost: Codable, Equatable, Sendable {
    static let maxBytes = 32_768

    var v = 1
    var kind: String
    var docID: UUID?
    var mark: ReaderMark?
    var id: UUID?
    /// Who made a mark that a group's new owner carried over to the doc's new room.
    var by: String?

    static func adding(_ mark: ReaderMark, to docID: UUID?, by: String? = nil) throws -> String {
        try RoomMarkPost(kind: GroupDocMarkKind.added, docID: docID, mark: mark, by: by).encoded()
    }

    static func removing(_ id: UUID, from docID: UUID?) throws -> String {
        try RoomMarkPost(kind: GroupDocMarkKind.removed, docID: docID, id: id).encoded()
    }

    private func encoded() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(self)
        guard data.count <= Self.maxBytes else { throw SharedRoomError.failed("Choose fewer words to mark.") }
        return String(decoding: data, as: UTF8.self)
    }

    static func decode(_ body: String) -> RoomMarkPost? {
        guard GroupDocMarkKind.isMark(body), let post = try? JSONDecoder().decode(RoomMarkPost.self, from: Data(body.utf8)),
              post.v == 1 else { return nil }
        return post
    }
}

/// A mark as the room has it: what it is and who made it.
struct RoomMark: Equatable, Sendable {
    var mark: ReaderMark
    var author: String
    /// Brought over by the group's new owner, on whose word it's this person's.
    var isCopy = false
}

/// The marks a room's posts add up to. Each mark is its own post, so two people marking at once lose nothing.
struct RoomMarkList: Equatable, Sendable {
    /// Someone who may delete in the group.
    static let removerLevel = 75

    private(set) var marks: [RoomMark] = []
    private var removed: Set<UUID> = []

    /// False when the body isn't about a mark.
    @discardableResult
    mutating func take(_ body: String, sender: String, level: Int) -> Bool {
        guard GroupDocMarkKind.isMark(body) else { return false }
        guard level >= 25, let post = RoomMarkPost.decode(body) else { return true }
        if post.kind == GroupDocMarkKind.added {
            guard let mark = post.mark, mark.anchor != nil, mark.kind == .highlight || mark.kind == .comment,
                  !removed.contains(mark.id), !marks.contains(where: { $0.mark.id == mark.id }) else { return true }
            // Only the owner's word moves a mark to another name.
            let copied = level >= 100 ? post.by : nil
            marks.append(RoomMark(mark: mark, author: copied ?? sender, isCopy: copied != nil && copied?.lowercased() != sender.lowercased()))
        } else if let id = post.id, let found = marks.firstIndex(where: { $0.mark.id == id }),
                  level >= Self.removerLevel || marks[found].author.lowercased() == sender.lowercased() {
            marks.remove(at: found)
            removed.insert(id)
        }
        return true
    }

    /// A group doc's marks, from the history its replay let through.
    static func read(_ history: SharedRoomHistory) -> RoomMarkList {
        var list = RoomMarkList()
        var levels: [String: Int] = [:]
        for event in history.events {
            switch event {
            case .roles(let now): levels = Dictionary(now.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: max)
            case .post(_, let sender, _, let body): list.take(body, sender: sender, level: levels[sender.lowercased()] ?? 0)
            case .unreadable: break
            }
        }
        return list
    }
}
