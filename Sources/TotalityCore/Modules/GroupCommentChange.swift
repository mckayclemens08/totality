import Foundation

/// The authenticated Matrix sender, never the payload, identifies the actor.
public struct GroupCommentChange: Codable, Sendable {
    public enum Action: String, Codable, Sendable { case edit, delete, resolve, reopen }
    private var kind = "commentChange"
    private var v = 1
    public let event: String
    public let action: Action
    public let text: String?

    public init(_ action: Action, event: String, text: String? = nil) {
        self.action = action
        self.event = event
        self.text = text?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func encoded() throws -> String {
        let body = String(decoding: try JSONEncoder().encode(self), as: UTF8.self)
        guard Self.decode(body) != nil else { throw SharedRoomError.failed("Check the comment length.") }
        return body
    }

    public static func decode(_ body: String) -> Self? {
        guard body.utf8.count <= 32768, let value = try? JSONDecoder().decode(Self.self, from: Data(body.utf8)),
              value.v == 1, value.kind == "commentChange", !value.event.isEmpty else { return nil }
        if value.action == .edit {
            guard let text = value.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  text.count <= GroupDocCommentPost.maxLength else { return nil }
        } else if value.text != nil { return nil }
        return value
    }

    public func apply(to comments: inout [GroupDocComment], sender: String, level: Int) -> Bool {
        guard level >= 25, let index = comments.firstIndex(where: { $0.id == event }) else { return false }
        let own = comments[index].origin == nil && comments[index].copiedBy == nil &&
            comments[index].author.lowercased() == sender.lowercased()
        switch action {
        case .edit:
            guard own, let text else { return false }
            comments[index].text = text
        case .delete:
            guard own else { return false }
            comments.remove(at: index)
        case .resolve, .reopen:
            guard own || level >= 50 else { return false }
            comments[index].resolved = action == .resolve
        }
        return true
    }
}
