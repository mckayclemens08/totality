import Foundation

/// A note one app leaves another inside an encrypted chat: "I opened your photo", or a call's setup. People
/// never see it as a message.
///
/// The chat kit's live timeline drops every message type it doesn't know, so a note sent as a type of our own
/// never reaches an open chat. A note is a plain `m.notice` instead: its words are what any other app would
/// show, and the real contents ride in the formatted half under our own format name.
public enum QuietNote {
    /// Every format of ours starts with this, so one from a newer version is hidden rather than shown.
    public static let prefix = "app.totality."

    public static func content(type: String, payload: String, words: String) throws -> String {
        let content = ["msgtype": "m.notice", "body": words, "format": type, "formatted_body": payload]
        return String(decoding: try JSONEncoder().encode(content), as: UTF8.self)
    }

    public static func isOurs(_ format: String) -> Bool { format.hasPrefix(prefix) }

    /// How many of a chat's unread messages are only notes. `newestLast` says, for each message from someone
    /// else, whether it's a note.
    public static func quietUnread(_ newestLast: [Bool], unread: Int) -> Int {
        newestLast.suffix(max(0, unread)).count { $0 }
    }
}

extension OnceEvent {
    /// What an app that doesn't know about open-once photos shows for it.
    public var words: String {
        let what = media == .video ? "video" : "photo"
        return switch kind {
        case .opened: "Opened the \(what)"
        case .replayed: "Replayed the \(what)"
        case .screenshot: "Took a screenshot of the \(what)"
        case .saved: "Saved the \(what) in chat"
        case .unsaved: "Removed the \(what) from the chat"
        }
    }
}
