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

    private func bytes(_ hex: String) -> Data {
        Data(stride(from: 0, to: hex.count, by: 2).compactMap { at in
            let start = hex.index(hex.startIndex, offsetBy: at)
            return UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16)
        })
    }
}
