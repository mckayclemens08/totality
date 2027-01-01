import Foundation

/// A group the signed-in person owns that must be handed over before deleting the account (GAP-05 / D5).
public struct OwnedGroupBlocker: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// Which backend steps an idempotent account deletion request runs through. Each step is safe to retry
/// independently if an earlier attempt stopped partway through (GAP-05 / D5).
public enum AccountDeletionStep: String, CaseIterable, Codable, Sendable {
    case accountDatabase = "account_database"
    case matrixAccount = "matrix_account"
    case sealedFiles = "sealed_files"
    case socialMedia = "social_media"
    case mailbox = "mailbox"
    case profileAndPhoto = "profile_and_photo"
    case pushTokens = "push_tokens"
    case groupInvites = "group_invites"
    case savedKeys = "saved_keys"

    public var label: String {
        switch self {
        case .accountDatabase: "Account database"
        case .matrixAccount: "Messages account"
        case .sealedFiles: "Sealed files"
        case .socialMedia: "Social media files"
        case .mailbox: "Mailbox"
        case .profileAndPhoto: "Profile card and photo"
        case .pushTokens: "Push tokens"
        case .groupInvites: "Group invites"
        case .savedKeys: "Saved keys"
        }
    }
}

/// The server enforces the deadline even if the phone's clock is wrong.
public struct AccountDeletionStatus: Codable, Equatable, Sendable {
    public let scheduledFor: Date
    public let completedSteps: [AccountDeletionStep]
    public let pendingSteps: [AccountDeletionStep]

    public init(
        scheduledFor: Date,
        completedSteps: [AccountDeletionStep] = [],
        pendingSteps: [AccountDeletionStep] = AccountDeletionStep.allCases
    ) {
        self.scheduledFor = scheduledFor
        self.completedSteps = completedSteps
        self.pendingSteps = pendingSteps
    }

    public static let gracePeriodDays = 7
    public func canCancel(at date: Date) -> Bool {
        date < scheduledFor && completedSteps.isEmpty
    }
    public static let backupRetentionNote = "Backups let go of deleted data about a week later."
    public static let othersCopyNote = "Messages you already sent stay on other people’s phones."

    /// Case-insensitive exact match against the signed-in username (without leading `@`).
    public static func usernameMatches(_ typed: String, expected: String) -> Bool {
        let cleaned = typed.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let name = cleaned.hasPrefix("@") ? String(cleaned.dropFirst()) : cleaned
        return !name.isEmpty && name == expected.lowercased()
    }
}
