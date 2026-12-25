import Foundation

/// Decision B7: 2FA is optional for everyone (strongly prompted), required for owners and admins of public
/// groups, and recovers via the account's recovery key.
public enum TwoFactorPolicy {
    public static func isRequired(isPublicGroupManager: Bool) -> Bool {
        isPublicGroupManager
    }

    public static func statusLabel(enabled: Bool, isPublicGroupManager: Bool) -> String {
        if enabled { return "On" }
        return isPublicGroupManager ? "Required" : "Off"
    }
}
