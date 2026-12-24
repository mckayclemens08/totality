import Foundation

/// What the app shares with its notification extension, which writes alerts' words on the phone when a
/// push arrives (issue 232). The extension is a separate process: it can read only the app group's folder
/// and settings and the app's own Keychain group. Nothing here leaves the phone.
public enum SharedContainer {
    public static let groupID = "group.app.totality.ios"

    /// The group's folder, or nil where there's no group (tests, the Mac).
    public static var url: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID)
    }

    /// The group's settings, or the app's own where there's no group.
    public static var defaults: UserDefaults {
        url == nil ? .standard : (UserDefaults(suiteName: groupID) ?? .standard)
    }

    /// The signed-in account's ID, for the extension. It is not a secret; it names the folder and the
    /// Keychain items the extension opens, and alerts carry it so a tap reaches the right account.
    public static var account: String? {
        get { defaults.string(forKey: "push.account") }
        set { defaults.set(newValue, forKey: "push.account") }
    }

    /// The signed-in Totality account, for the share sheet, whether or not Messages has connected yet.
    public static var signedInAccount: String? {
        get { defaults.string(forKey: "share.account") }
        set { defaults.set(newValue, forKey: "share.account") }
    }

    /// Whether this phone told the push service it shows Messages alerts itself, through the extension.
    /// Until then the server sends silent wakes and the app posts the alerts.
    public static var showsVisibleAlerts: Bool {
        get { defaults.bool(forKey: "push.visible") }
        set { defaults.set(newValue, forKey: "push.visible") }
    }

    /// Whether the homeserver has this phone as a pusher right now. With visible alerts on and this set,
    /// the extension shows Messages alerts and the app doesn't post them again.
    public static var matrixPusherActive: Bool {
        get { defaults.bool(forKey: "push.matrix") }
        set { defaults.set(newValue, forKey: "push.matrix") }
    }

    /// Whether the push service has this phone's call token, so a call rings it. The extension then leaves the
    /// chat's own "Voice call" alert quiet, since the phone is already ringing.
    public static var ringsCalls: Bool {
        get { defaults.bool(forKey: "push.rings") }
        set { defaults.set(newValue, forKey: "push.rings") }
    }

    /// Copies a value saved in the app's own settings into the group's, once, so the extension sees it.
    public static func adopt(_ key: String, from old: UserDefaults = .standard) {
        let shared = defaults
        guard shared !== old, shared.object(forKey: key) == nil, let value = old.object(forKey: key) else { return }
        shared.set(value, forKey: key)
    }
}
