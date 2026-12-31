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

    /// Short display labels keep the stored values and the moderation API stable.
    public var label: String {
        switch self {
        case .harassment: "Harassment"
        case .violence: "Violence"
        case .nudity: "Sexual content"
        default: rawValue
        }
    }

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
    case publicGroup(name: String)

    /// Opening the sheet never submits a report. Send is always an explicit tap.
    public var initialReason: ReportReason? {
        if case .chat = self { return .spam }
        return nil
    }

    public var title: String {
        switch self {
        case .chat: "Report"
        case .person(let handle): "Report \(handle)"
        case .post: "Report post"
        case .comment: "Report comment"
        case .email: "Report email"
        case .publicGroup: "Report group"
        }
    }

    /// Plain, literally true disclosure matching standing rule 5 and the approved mockup check.
    /// Reports never include message or email bodies.
    public var disclosure: String {
        switch self {
        case .chat:
            "Sends the chat ID and your reason to Totality. No messages are included."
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
        case .publicGroup:
            "Sends which public group this is and your reason to Totality's moderator. The owner isn't told who reported it."
        case .email:
            "No email body is sent with this report — only the sender address and your reason."
        }
    }
}
