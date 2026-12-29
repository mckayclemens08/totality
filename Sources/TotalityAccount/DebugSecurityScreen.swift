#if DEBUG
import CryptoKit
import Foundation
import SwiftUI
import TotalityCore
import TotalityUI

/// Prepare the checked slot before mounting the scanner, and never borrow the
/// signed-in account's backup, authenticator or browser service.
struct DebugSecurityScreen: View {
    let route: String
    @State private var signIn: AccountModel?
    @State private var browser: PairBrowserModel?
    @State private var factor: TwoFactorModel?
    @State private var failed = false

    var body: some View {
        Group {
            if let signIn {
                SignInFlow(model: signIn, start: .signIn)
            } else if let browser {
                PairBrowserScreen(model: browser)
            } else if let factor {
                TwoFactorScreen(model: factor, isCapture: true)
            } else if failed {
                ProblemText("Couldn’t prepare the preview.")
            } else {
                LoadingCard("Account", status: "Loading")
            }
        }
        .task {
            guard signIn == nil, browser == nil, factor == nil else { return }
            do {
                if route == "setup-code" {
                    signIn = await DebugPreviewAccount.codeSignIn()
                } else if route == "pair-confirm" {
                    browser = await DebugPreviewAccount.checkedBrowser()
                } else {
                    factor = try await DebugPreviewAccount.twoFactor(route: route)
                }
            } catch { failed = true }
        }
    }
}

extension DebugPreviewAccount {
    static func checkedBrowser() async -> PairBrowserModel {
        let slot = PreviewBrowser()
        let model = PairBrowserModel(service: slot, rootKey: { try ContentRootKey.generate() }, keyIsBackedUp: { true })
        let secret = Curve25519.KeyAgreement.PrivateKey().rawRepresentation.hexString
        let hash = BrowserPairing.keyHash(browserPublicKey: slot.key)
        await model.scanned("totality-pair/1/\(slot.id.uuidString.lowercased())/\(secret)/\(hash)")
        return model
    }

    static func twoFactor(route: String) async throws -> TwoFactorModel {
        let recovery = try RecoveryKey.generate()
        let service = try PreviewAuthenticator(recovery: recovery, enabled: route == "tf-off")
        guard let marks = UserDefaults(suiteName: "totality.debug.authenticator.\(service.account)") else { throw AccountError.failed }
        let saved = SavedRecoveryKeys(store: PreviewKeys())
        try saved.save(recovery, account: service.account, username: nil, madeAt: nil)
        let backup = BackupModel(service: service, content: service, saved: saved, marks: marks)
        let model = TwoFactorModel(service: service, backup: backup, marks: marks)
        await backup.load()
        await model.openFromAccount(startsMove: false)
        if route == "tf-off" {
            model.ask(for: .turnOff)
        } else {
            await model.turnOn()
            if route == "tf-code", case .scan(let setup) = model.step {
                await model.submitSetupCode("000000", for: setup)
            }
        }
        return model
    }
}

private struct PreviewBrowser: BrowserPairingService {
    let id = UUID()
    let key = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation

    func slot(id: UUID) async throws -> PairingSlot {
        guard id == self.id else { throw PairingServiceError.gone }
        return PairingSlot(browserPublicKey: key, deviceLabel: "Safari on a Mac")
    }

    func send(_ sealed: BrowserPairing.Sealed, to id: UUID) async throws {
        guard id == self.id else { throw PairingServiceError.gone }
    }
}

private final class PreviewKeys: ListableKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: Data] = [:]
    func names() -> [String] { lock.withLock { Array(entries.keys) } }
    func load(_ name: String) -> Data? { lock.withLock { entries[name] } }
    func save(_ data: Data, as name: String) { lock.withLock { entries[name] = data } }
    func delete(_ name: String) { lock.withLock { entries[name] = nil } }
}

/// One already joined, disposable phone. No code entered in a capture can
/// enroll an authenticator or disable one.
private struct PreviewAuthenticator: KeyBackupService, ContentKeyAccess, TwoFactorService {
    let account = UUID().uuidString
    let root: ContentRootKey
    let backup: KeyBackup
    let enabled: Bool
    let resetKey: String

    init(recovery: RecoveryKey, enabled: Bool) throws {
        self.enabled = enabled
        root = try ContentRootKey.generate()
        backup = try KeyBackup.seal(root, with: recovery)
        resetKey = try TwoFactorResetKey(recovery).publicKey
    }

    func signedInAccountID() async -> String? { account }
    func fetchBackup(for account: String) async throws -> FetchedBackup? {
        FetchedBackup(backup: backup, inSupabase: true)
    }
    func hasUploadedContent(for account: String) async throws -> Bool { false }
    func saveBackup(_ backup: KeyBackup, for account: String) async throws { throw AccountError.failed }
    func restoreSupabaseCopy(_ backup: KeyBackup, for account: String) async -> Bool { true }
    func copyBackupToMatrix(_ backup: KeyBackup, for account: String) async -> Bool { true }
    func rootKey() async throws -> ContentRootKey { root }
    func adopt(_ key: ContentRootKey) async throws -> KeyMoveReport { throw AccountError.failed }
    func keyOwner() async throws -> String? { account }
    func claim(for account: String) async throws {}
    func settleExistingInstall(signedInAccount: String?) async throws {}
    func reassign(to account: String, provenBy key: ContentRootKey) async throws { throw AccountError.failed }
    func release(by account: String) async throws { throw AccountError.failed }
    func resetEmptyDevice() async throws { throw AccountError.failed }
    func hasSealedContent() async throws -> Bool { false }
    func joinedBackup() async throws -> String? { backup.fingerprint }
    func markJoined(_ fingerprint: String) async throws {}

    func twoFactorSince() async throws -> Date? { enabled ? .now : nil }
    func recoveryIsReady() async throws -> Bool { true }
    func twoFactorResetKey() async throws -> String? { enabled ? resetKey : nil }
    func setTwoFactorResetKey(_ key: String) async throws { throw AccountError.failed }
    func startTwoFactor() async throws -> TwoFactorSetup {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        let key = String((0..<32).map { _ in alphabet[Int.random(in: alphabet.indices)] })
        return TwoFactorSetup(id: UUID().uuidString, key: key, username: "preview_user")
    }
    func cancelTwoFactor(_ setup: TwoFactorSetup) async {}
    func finishTwoFactor(_ setup: TwoFactorSetup, code: String) async throws { throw AccountError.wrongCode }
    func removeOldAuthenticators() async throws { throw AccountError.failed }
    func proveTwoFactor(code: String) async throws { throw AccountError.wrongCode }
    func turnOffTwoFactor(code: String) async throws { throw AccountError.wrongCode }
}
#endif
