import Foundation

/// The one list of report reasons used everywhere in Totality (Ruling C5, GAP-60).
/// Reports never include message, email, or private post bodies.
public enum ReportReason: String, CaseIterable, Identifiable, Codable, Sendable {
    case spam = "Spam"
    case harassment = "Harassment or bullying"
    case hate = "Hate"
    case violence = "Violence or threats"
    case nudity = "Nudity or sexual content"
    case selfHarm = "Self-harm"
    case falseInfo = "False information"
    case other = "Something else"

    public var id: String { rawValue }

    /// Short sentence suitable for server report submission that contains only the reason, never content.
    public var sentence: String {
        switch self {
        case .spam: "Reported as spam"
        case .harassment: "Reported for harassment or bullying"
        case .hate: "Reported for hate"
        case .violence: "Reported for violence or threats"
        case .nudity: "Reported for nudity or sexual content"
        case .selfHarm: "Reported for self-harm"
        case .falseInfo: "Reported for false information"
        case .other: "Reported by a member"
        }
    }
}

/// What is being reported, used to pick an accurate privacy disclosure with zero message/email bodies.
public enum ReportTargetKind: Equatable, Sendable {
    case chat(name: String?)
    case person(handle: String)
    case post(handle: String, isEncrypted: Bool)
    case comment(handle: String, isEncrypted: Bool)
    case email(sender: String)

    public var title: String {
        switch self {
        case .chat: "Report chat"
        case .person(let handle): "Report \(handle)"
        case .post: "Report post"
        case .comment: "Report comment"
        case .email: "Report email"
        }
    }

    /// Plain, literally true disclosure matching standing rule 5 and the approved mockup check.
    /// Reports never include message or email bodies.
    public var disclosure: String {
        switch self {
        case .chat:
            "End-to-end encrypted. No messages are sent with this report — only the chat ID and your reason go to the moderator."
        case .person(let handle):
            "Reports go to Totality's moderator. No messages are included, and \(handle) isn't told who reported them."
        case .post(let handle, let isEncrypted):
            isEncrypted
                ? "This post is end-to-end encrypted. Only who you reported and your reason go to the moderator — never the post itself."
                : "Reports go to Totality's moderator. No messages are included, and \(handle) isn't told who reported them."
        case .comment(let handle, let isEncrypted):
            isEncrypted
                ? "This comment is end-to-end encrypted. Only who you reported and your reason go to the moderator — never the comment itself."
                : "Reports go to Totality's moderator. No messages are included, and \(handle) isn't told who reported them."
        case .email:
            "No email body is sent with this report — only the sender address and your reason."
        }
    }
}
