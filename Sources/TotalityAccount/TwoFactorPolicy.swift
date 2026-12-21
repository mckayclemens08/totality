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
            return "Planned policy: two-factor authentication will be required while you own or manage a public group, with recovery via your recovery key once server-side MFA is enabled."
        }
        return "Planned policy: two-factor authentication is strongly recommended, with recovery via your recovery key once server-side MFA is enabled."
    }

    public static let recoveryUsesRecoveryKey = true
}
