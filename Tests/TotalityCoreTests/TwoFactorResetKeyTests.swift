import CryptoKit
import Foundation
import Testing
@testable import TotalityCore

@Suite("The key that gets you back in without an authenticator")
struct TwoFactorResetKeyTests {
    private let recovery = try! RecoveryKey(bytes: Data(0..<32))
    private let account = UUID(uuidString: "0F0E0D0C-0B0A-4908-8706-050403020100")!

    /// The vector was made with Node's HKDF and Ed25519, so the two sides can't drift apart.
    @Test func theSameRecoveryKeyAlwaysMakesTheSameKey() throws {
        #expect(try TwoFactorResetKey(recovery).publicKey == "f4ab57d37db7b6e4f5150488e9a6d982eb6531e0f61a49feceac9689cde488f6")
        #expect(try TwoFactorResetKey(RecoveryKey.generate()).publicKey != TwoFactorResetKey(recovery).publicKey)
    }

    @Test func anAnswerIsForOneAccountAndOneChallenge() throws {
        let key = try TwoFactorResetKey(recovery)
        let challenge = String(repeating: "ab", count: 32)
        let signature = try bytes(key.answer(account: account, challenge: challenge))
        let pub = try Curve25519.Signing.PublicKey(rawRepresentation: bytes(key.publicKey))
        let signed = Data("totality/two-factor-reset/v1\n0f0e0d0c-0b0a-4908-8706-050403020100\n\(challenge)".utf8)
        #expect(pub.isValidSignature(signature, for: signed))
        #expect(!pub.isValidSignature(signature, for: TwoFactorResetKey.message(account: UUID(), challenge: challenge)))
        #expect(!pub.isValidSignature(signature, for: TwoFactorResetKey.message(account: account, challenge: String(repeating: "cd", count: 32))))
    }

    /// It's apart from the keys that lock the backup, and making it changes no key.
    @Test func theBackupStillOpensWithTheRecoveryKeyAndNotWithThis() throws {
        let root = try ContentRootKey.generate()
        let backup = try KeyBackup.seal(root, with: recovery)
        let reset = try TwoFactorResetKey(recovery)
        #expect(try backup.open(with: recovery) == root)
        #expect(!backup.opens(with: try RecoveryKey(bytes: bytes(reset.publicKey))))
    }
}

@Suite("The key that replaces a forgotten password")
struct PasswordResetKeyTests {
    private let recovery = try! RecoveryKey(bytes: Data(0..<32))
    private let challenge = String(repeating: "ab", count: 54)

    /// The vectors were made with Node, so the app and the password-reset function can't drift apart.
    @Test func theSameRecoveryKeyAlwaysMakesTheSameKey() throws {
        #expect(try PasswordResetKey(recovery).publicKey == "ea745560b5da48886f2a8b2590edfb56f1eec0b920ba840e8e6bfedef06a5760")
        #expect(try PasswordResetKey(recovery).publicKey != TwoFactorResetKey(recovery).publicKey, "one is never an answer to the other")
    }

    @Test func anAnswerIsForOneUsernameOneChallengeAndOnePassword() throws {
        let key = try PasswordResetKey(recovery)
        let signature = try bytes(key.answer(username: "maddie_h", challenge: challenge, newPassword: "lake loop at dawn"))
        let pub = try Curve25519.Signing.PublicKey(rawRepresentation: bytes(key.publicKey))
        let hash = "ed73defa45de816add4cae9c2e010f815178d53e50236fa9bdc8a424a5d40077"
        #expect(pub.isValidSignature(signature, for: Data("totality/password-reset/v1\nmaddie_h\n\(challenge)\n\(hash)".utf8)))
        for other in [
            PasswordResetKey.message(username: "maddie_x", challenge: challenge, newPassword: "lake loop at dawn"),
            PasswordResetKey.message(username: "maddie_h", challenge: String(repeating: "cd", count: 54), newPassword: "lake loop at dawn"),
            PasswordResetKey.message(username: "maddie_h", challenge: challenge, newPassword: "lake loop at dusk"),
        ] {
            #expect(!pub.isValidSignature(signature, for: other))
        }
    }

    @Test func itOpensNothing() throws {
        let backup = try KeyBackup.seal(try ContentRootKey.generate(), with: recovery)
        #expect(!backup.opens(with: try RecoveryKey(bytes: bytes(PasswordResetKey(recovery).publicKey))))
    }
}

private func bytes(_ hex: String) -> Data {
    Data(stride(from: 0, to: hex.count, by: 2).compactMap { at in
        let start = hex.index(hex.startIndex, offsetBy: at)
        return UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16)
    })
}
