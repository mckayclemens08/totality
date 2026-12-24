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

    private static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }
}
