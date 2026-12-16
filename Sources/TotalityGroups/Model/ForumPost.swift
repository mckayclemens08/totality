import Foundation
import TotalityCore

/// A post inside the group's encrypted forum room.
struct ForumPost: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case topic, reply, answer, lock, edit, remove, contentSnapshot
    }

    var v = 1
    var kind: Kind
    var id: UUID?
    var topic: UUID?
    var parent: UUID?
    var reply: UUID?
    var title: String?
    var tags: [String]?
    var body: String?
    var locked: Bool?
    var part: Int?
    var parts: Int?
    var chunk: Data?

    private var byteLimit: Int { kind == .contentSnapshot ? 24_000 : 65_536 }

    func encoded() throws -> String {
        let encoder = JSONEncoder()
        // Base64 parts keep their size even when they contain many slashes.
        encoder.outputFormatting = .withoutEscapingSlashes
        let data = try encoder.encode(self)
        guard data.count <= byteLimit, valid else {
            throw SharedRoomError.failed("Check the title, tags and length of your post.")
        }
        return String(decoding: data, as: UTF8.self)
    }

    static func decode(_ body: String) -> Self? {
        guard body.utf8.count <= 65_536, let post = try? JSONDecoder().decode(Self.self, from: Data(body.utf8)),
              body.utf8.count <= post.byteLimit, post.valid else { return nil }
        return post
    }

    static func label(_ value: String, limit: Int) -> Bool {
        !value.isEmpty && value.count <= limit && value == value.trimmingCharacters(in: .whitespacesAndNewlines)
            && !value.contains(where: \.isNewline)
    }

    var valid: Bool {
        guard v == 1, (body?.count ?? 0) <= 20_000 else { return false }
        if let title, !Self.label(title, limit: 120) { return false }
        if let tags, tags.count > 3 || !tags.allSatisfy({ Self.label($0, limit: 24) }) { return false }
        switch kind {
        case .topic: return id != nil && title != nil && tags != nil && body != nil
        case .reply: return id != nil && topic != nil && body?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        case .lock: return topic != nil && locked != nil
        case .answer: return topic != nil
        case .edit: return id != nil && (title != nil || tags != nil || body != nil)
        case .remove: return id != nil
        case .contentSnapshot:
            guard let part, let parts, let chunk else { return false }
            return id != nil && part > 0 && part <= parts && !chunk.isEmpty
        }
    }
}
