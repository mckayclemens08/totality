import Foundation

/// Decision B7: 2FA is optional for everyone (strongly prompted), required for owners and admins of public
/// groups, and recovers via the account's recovery key.
public enum TwoFactorPolicy {
    public static func isRequired(isPublicGroupManager: Bool) -> Bool {
        isPublicGroupManager
    }

    public static func statusLabel(enabled: Bool, isPublicGroupManager: Bool) -> String {
        if enabled { return "On" }
        return isPublicGroupManager ? "Required" : "Recommended"
    }

    public static func requirementMessage(isPublicGroupManager: Bool) -> String {
        if isPublicGroupManager {
            return "Once it is, you'll need it while you own or manage a public group. Your recovery key gets you back in if you lose your second step."
        }
        return "Once it is, your recovery key gets you back in if you lose your second step."
    }

    public static let recoveryUsesRecoveryKey = true
}
