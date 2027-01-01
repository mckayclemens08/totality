import CryptoKit
import Foundation

/// A signing key made from the recovery key, for getting back in without an authenticator app. The account
/// server keeps the public half. It opens nothing: HKDF keeps it apart from what locks the key backup, and
/// neither half says anything about the recovery key (docs/two-factor-security.md).
public struct TwoFactorResetKey: Sendable {
    private static let label = "totality/two-factor-reset/v1"
    private let key: Curve25519.Signing.PrivateKey

    public init(_ recovery: RecoveryKey) throws {
        let seed = hkdf(ikm: recovery.bytes, salt: Data(Self.label.utf8), info: Data("signing key".utf8), length: 32)
        key = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
    }

    /// 64 hex characters, as the account server keeps it.
    public var publicKey: String { Self.hex(key.publicKey.rawRepresentation) }

    /// Signs the server's one-time challenge for this account. The two-factor-reset function in `supabase/` checks
    /// the same bytes.
    public func answer(account: UUID, challenge: String) throws -> String {
        Self.hex(try key.signature(for: Self.message(account: account, challenge: challenge)))
    }

    static func message(account: UUID, challenge: String) -> Data {
        Data("\(label)\n\(account.uuidString.lowercased())\n\(challenge)".utf8)
    }

    fileprivate static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }
}

/// A signing key made from the recovery key, for replacing a forgotten password. Like the one above, the account
/// server keeps only the public half and it opens nothing. Its own label keeps the two apart, so an answer to one
/// is never an answer to the other (docs/simpler-setup.md).
public struct PasswordResetKey: Sendable {
    private static let label = "totality/password-reset/v1"
    private let key: Curve25519.Signing.PrivateKey

    public init(_ recovery: RecoveryKey) throws {
        let seed = hkdf(ikm: recovery.bytes, salt: Data(Self.label.utf8), info: Data("signing key".utf8), length: 32)
        key = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
    }

    /// 64 hex characters, as the account server keeps it.
    public var publicKey: String { TwoFactorResetKey.hex(key.publicKey.rawRepresentation) }

    /// Signs the server's challenge for this username and this new password, so it can set no other. The
    /// password-reset function in `supabase/` checks the same bytes.
    public func answer(username: String, challenge: String, newPassword: String) throws -> String {
        TwoFactorResetKey.hex(try key.signature(for: Self.message(username: username, challenge: challenge, newPassword: newPassword)))
    }

    static func message(username: String, challenge: String, newPassword: String) -> Data {
        let hash = TwoFactorResetKey.hex(Data(SHA256.hash(data: Data(newPassword.utf8))))
        return Data("\(label)\n\(username)\n\(challenge)\n\(hash)".utf8)
    }

    /// Signs a one-time challenge authorizing replacement of `oldKeyID` with `backup` and its reset keys.
    /// The `replace-key-backup` function in `supabase/` checks the exact same bytes.
    public func answerReplaceKeyBackup(
        owner: String,
        challenge: String,
        oldKeyID: String,
        backup: KeyBackup,
        newPasswordResetKey: String,
        newTwoFactorResetKey: String?
    ) throws -> String {
        let message = Self.replaceKeyBackupMessage(
            owner: owner,
            challenge: challenge,
            oldKeyID: oldKeyID,
            backup: backup,
            newPasswordResetKey: newPasswordResetKey,
            newTwoFactorResetKey: newTwoFactorResetKey
        )
        return TwoFactorResetKey.hex(try key.signature(for: message))
    }

    public static func replaceKeyBackupMessage(
        owner: String,
        challenge: String,
        oldKeyID: String,
        backup: KeyBackup,
        newPasswordResetKey: String,
        newTwoFactorResetKey: String?
    ) -> Data {
        let lines = [
            "totality/replace-key-backup/v1",
            owner.lowercased(),
            challenge,
            oldKeyID,
            backup.keyID,
            backup.replacementDigest,
            newPasswordResetKey,
            newTwoFactorResetKey ?? "",
        ]
        return Data(lines.joined(separator: "\n").utf8)
    }
}
