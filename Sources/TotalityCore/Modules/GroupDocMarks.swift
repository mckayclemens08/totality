import Foundation

/// The posts in a doc's room that make or remove a highlight or a note on its words. They're sealed like every
/// post in the room, and an app from before marks leaves them alone.
public enum GroupDocMarkKind {
    public static let added = "docMark"
    public static let removed = "docMarkRemoved"

    public static func isMark(_ body: String) -> Bool {
        struct Head: Decodable { var kind: String? }
        guard body.utf8.count <= 32_768, let head = try? JSONDecoder().decode(Head.self, from: Data(body.utf8)) else { return false }
        return head.kind == added || head.kind == removed
    }
}
