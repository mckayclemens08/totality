import CryptoKit
import Foundation
import Testing
import TotalityCore
@testable import TotalityAccount

/// This device's corner of iCloud Keychain. `refuses` is a Keychain that says no, `forgets` one that says yes and keeps nothing.
final class MemoryKeychain: ListableKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var secrets: [String: Data] = [:]
    var refuses = false
    var forgets = false

    func load(_ name: String) throws -> Data? { lock.withLock { secrets[name] } }
    func save(_ data: Data, as name: String) throws {
        if refuses { throw KeyStoreError.keyMissing }
        if !forgets { lock.withLock { secrets[name] = data } }
    }
    func delete(_ name: String) throws { _ = lock.withLock { secrets.removeValue(forKey: name) } }
    func names() throws -> [String] { lock.withLock { Array(secrets.keys) } }
}

extension BackupModel {
    /// With nothing kept on the device yet.
    convenience init(service: any KeyBackupService, content: any ContentKeyAccess) {
        self.init(
            service: service, content: content, saved: SavedRecoveryKeys(store: MemoryKeychain()),
            marks: UserDefaults(suiteName: "test.\(UUID().uuidString)")!
        )
    }
}

actor FakeBackupService: KeyBackupService {
    var stored: KeyBackup?
    var account: String? = "user-1"
    var inSupabase = true
    var supabaseRestores = true
    var fetchError: AccountError?
    var saveError: AccountError?
    var matrixWorks = true
    /// Stands in for another device saving first.
    var raceWinner: KeyBackup?
    private(set) var matrixCopies: [KeyBackup] = []
    private(set) var matrixReplacements: [(backup: KeyBackup, replacing: String)] = []
    private(set) var supabaseRestoreCount = 0
    private(set) var saves = 0
    var beginReplaceError: AccountError?
    var finishReplaceOutcome: ReplaceBackupOutcome?
    var finishThrowsAfterCommit = false
    var finishThrowsBeforeCommit = false
    var replaceMatrixWorks = true
    private var usedChallenges: Set<String> = []
    private var challengeCounter = 0
    /// The public half of the password-reset key, as the server keeps it: the first one stays.
    private(set) var resetKey: String?
    private(set) var twoFactorResetKey: String?
    private(set) var replaceCalls = 0
    private(set) var fetchCalls = 0
    func clearResetKey() { resetKey = nil }
    func setBeginReplaceError(_ error: AccountError?) { beginReplaceError = error }
    func setFinishReplaceOutcome(_ outcome: ReplaceBackupOutcome?) { finishReplaceOutcome = outcome }
    func setFinishThrowsAfterCommit(_ flag: Bool) { finishThrowsAfterCommit = flag }
    func setFinishThrowsBeforeCommit(_ flag: Bool) { finishThrowsBeforeCommit = flag }
    func setReplaceMatrixWorks(_ works: Bool) { replaceMatrixWorks = works }
    func setResetKey(_ key: String?) { resetKey = key }
    private var needsProof = false
    func requireProof() { needsProof = true }
    func setPasswordResetKey(_ key: String, for account: String) async throws -> Bool? {
        if needsProof && resetKey == nil { throw ResetProofRequired() }
        guard account == self.account else { return nil }
        if resetKey == nil { resetKey = key }
        return resetKey == key
    }
    func signedInUsername() async -> String? { account == nil ? nil : "mckayclemens" }

    func set(stored: KeyBackup?, inSupabase: Bool = true) {
        self.stored = stored
        self.inSupabase = inSupabase
    }
    func set(account: String?) { self.account = account }
    func setSupabaseRestores(_ works: Bool) { supabaseRestores = works }
    func signedInAccountID() async -> String? { account }
    func fail(fetch: AccountError? = nil, save: AccountError? = nil) {
        fetchError = fetch
        saveError = save
    }
    func setMatrixWorks(_ works: Bool) { matrixWorks = works }
    func setRaceWinner(_ backup: KeyBackup) { raceWinner = backup }

    var hasUploads = false
    func setUploaded() { hasUploads = true }
    func hasUploadedContent(for account: String) async throws -> Bool { hasUploads }
    /// Runs just before the backup is saved, as when someone signs out in the middle.
    var beforeSaving: (@Sendable () async -> Void)?
    func setBeforeSaving(_ work: @escaping @Sendable () async -> Void) { beforeSaving = work }

    func fetchBackup(for account: String) async throws -> FetchedBackup? {
        fetchCalls += 1
        if let fetchError { throw fetchError }
        return stored.map { FetchedBackup(backup: $0, inSupabase: inSupabase, savedAt: inSupabase ? .distantPast : nil) }
    }
    func saveBackup(_ backup: KeyBackup, for account: String) async throws {
        await beforeSaving?()
        guard account == self.account else { throw AccountError.failed }
        if let saveError { throw saveError }
        if let raceWinner {
            stored = raceWinner
            throw AccountError.backupExists
        }
        stored = backup
        saves += 1
    }
    func restoreSupabaseCopy(_ backup: KeyBackup, for account: String) async -> Bool {
        supabaseRestoreCount += 1
        return supabaseRestores
    }
    func copyBackupToMatrix(_ backup: KeyBackup, for account: String) async -> Bool {
        matrixCopies.append(backup)
        return matrixWorks
    }
    func beginReplaceBackup(replacing expectedKeyID: String, for account: String) async throws -> String {
        guard account == self.account else { throw AccountError.failed }
        if let beginReplaceError { throw beginReplaceError }
        challengeCounter += 1
        return String(format: "%0108x", challengeCounter)
    }

    func finishReplaceBackup(
        challenge: String,
        replacing expectedKeyID: String,
        backup: KeyBackup,
        passwordResetKey: String,
        twoFactorResetKey: String?,
        signature: String,
        for account: String
    ) async throws -> ReplaceBackupOutcome {
        replaceCalls += 1
        guard account == self.account else { throw AccountError.failed }
        if finishThrowsBeforeCommit { throw AccountError.offline }
        if let finishReplaceOutcome { return finishReplaceOutcome }
        guard !usedChallenges.contains(challenge), let resetKey else { return .refused }
        guard stored?.keyID == expectedKeyID else { return .conflict }
        guard let pubBytes = Data(hexString: resetKey),
              let sigBytes = Data(hexString: signature),
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: pubBytes) else {
            return .refused
        }
        let message = PasswordResetKey.replaceKeyBackupMessage(
            owner: account,
            challenge: challenge,
            oldKeyID: expectedKeyID,
            backup: backup,
            newPasswordResetKey: passwordResetKey,
            newTwoFactorResetKey: twoFactorResetKey
        )
        guard publicKey.isValidSignature(sigBytes, for: message) else { return .refused }
        usedChallenges.insert(challenge)
        stored = backup
        self.resetKey = passwordResetKey
        self.twoFactorResetKey = twoFactorResetKey
        if finishThrowsAfterCommit { throw AccountError.offline }
        return .replaced
    }
    func replaceBackupInMatrix(_ backup: KeyBackup, replacing expectedKeyID: String, for account: String) async -> Bool {
        matrixReplacements.append((backup, expectedKeyID))
        return replaceMatrixWorks
    }
}

actor FakeContentKeys: ContentKeyAccess {
    var key: ContentRootKey
    var joined: String?
    var owner: String?
    var sealedContent = false
    var settled = false
    private(set) var resets = 0
    var adoptError: Error?
    var report = KeyMoveReport(moved: 0, unreadable: 0)
    private(set) var adopted: [ContentRootKey] = []

    init(key: ContentRootKey) { self.key = key }
    func failAdopting() { adoptError = CryptoError.authenticationFailed }
    func setReport(_ report: KeyMoveReport) { self.report = report }
    func setJoined(_ fingerprint: String) { joined = fingerprint }
    func setOwner(_ owner: String) { self.owner = owner }
    func setSealedContent(_ present: Bool) { sealedContent = present }
    func setRootKeyMissing() { rootKeyMissing = true }

    private var rootKeyMissing = false
    func rootKey() async throws -> ContentRootKey {
        if rootKeyMissing { throw KeyStoreError.keyMissing }
        return key
    }
    func settleExistingInstall(signedInAccount: String?) async throws {
        guard !settled else { return }
        settled = true
        if owner == nil { owner = signedInAccount }
    }
    func hasSealedContent() async throws -> Bool { sealedContent }
    func reassign(to account: String, provenBy key: ContentRootKey) async throws {
        guard key == self.key else { throw ContentKeyError.keyDoesNotOpenContent }
        owner = account
    }
    func release(by account: String) async throws {
        guard owner == account else { throw ContentKeyError.otherAccount }
        guard joined == nil else { throw ContentKeyError.notAllowedNow }
        owner = nil
    }
    func resetEmptyDevice() async throws {
        guard !sealedContent else { throw ContentKeyError.notAllowedNow }
        resets += 1
        key = try ContentRootKey.generate()
        owner = nil
        joined = nil
    }
    func adopt(_ key: ContentRootKey) async throws -> KeyMoveReport {
        if let adoptError { throw adoptError }
        adopted.append(key)
        self.key = key
        return report
    }
    func keyOwner() async throws -> String? { owner }
    func claim(for account: String) async throws {
        if let owner, owner != account { throw ContentKeyError.otherAccount }
        owner = account
    }
    func joinedBackup() async throws -> String? { joined }
    func markJoined(_ fingerprint: String) async throws { joined = fingerprint }
}

@MainActor
@Suite struct BackupModelTests {
    private func setUp() throws -> (model: BackupModel, service: FakeBackupService, content: FakeContentKeys) {
        let service = FakeBackupService()
        let content = FakeContentKeys(key: try ContentRootKey.generate())
        return (BackupModel(service: service, content: content), service, content)
    }

    private func setUp(_ keychain: MemoryKeychain, marks: UserDefaults? = nil) throws -> (model: BackupModel, service: FakeBackupService, content: FakeContentKeys) {
        let service = FakeBackupService()
        let content = FakeContentKeys(key: try ContentRootKey.generate())
        return (device(service, content, keychain, marks: marks), service, content)
    }

    private func device(_ service: FakeBackupService, _ content: FakeContentKeys, _ keychain: MemoryKeychain, marks: UserDefaults? = nil) -> BackupModel {
        BackupModel(
            service: service, content: content, saved: SavedRecoveryKeys(store: keychain),
            marks: marks ?? UserDefaults(suiteName: "test.\(UUID().uuidString)")!
        )
    }

    @Test func localCopyIsUsableBeforeTheSecondServerAnswers() async throws {
        let (model, _, _) = try setUp(MemoryKeychain())
        await model.joinIfPossible()
        #expect(model.phase == .checking)
        let key = try #require(await model.savedKey())
        #expect(model.canUseRecoveryCopy)
        #expect(model.matchesSavedCopy(key.encoded))
        #expect(!model.matchesSavedCopy("wrong copy"))
        #expect(!model.verify(key.encoded))
        await model.accountSignedOut()
        #expect(!model.matchesSavedCopy(key.encoded))
    }

    @Test func openingRecoveryReusesTheVerifiedCopy() async throws {
        let (model, service, _) = try setUp(MemoryKeychain())
        #expect(!model.canUseRecoveryCopy)
        await model.openRecoverySheet()
        #expect(model.canUseRecoveryCopy)
        let key = try #require(await model.savedKey())
        #expect(model.verify(key.encoded))
        #expect(!model.verify("wrong copy"))
        await model.openRecoverySheet()
        #expect(await service.matrixCopies.count == 1)
        await model.accountSignedOut()
        #expect(!model.canUseRecoveryCopy)
        #expect(!model.verify(key.encoded))
    }

    private let ready = BackupModel.Phase.ready(BackupCopies(supabase: true, matrix: true))

    @Test("A new account's key is made by itself, kept here, and opens the backup that went up")
    func aNewAccountGetsAKey() async throws {
        let keychain = MemoryKeychain()
        let (model, service, content) = try setUp(keychain)
        let own = await content.key
        await model.load()
        #expect(model.phase == ready)
        let stored = try #require(await service.stored)
        let key = try #require(await model.savedKey())
        #expect(try stored.open(with: key) == own)
        #expect(await content.joined == stored.fingerprint)
        #expect(await content.owner == "user-1")
        #expect(await content.adopted.isEmpty)
        #expect(await service.matrixCopies.count == 1)
        #expect(model.isKeyHere && model.remindsToCopy)
        #expect(await service.resetKey == (try PasswordResetKey(key).publicKey))
        #expect(model.canResetPassword == true)
        #expect(try keychain.names().count == 1)
    }

    @Test("Opening Home never waits for the Matrix copy, and the next look makes it")
    func signingInSkipsTheMatrixCopy() async throws {
        let (model, service, content) = try setUp()
        await model.joinIfPossible()
        #expect(model.phase == .checking)
        #expect(await content.joined != nil)
        #expect(await service.matrixCopies.isEmpty)
        await model.load()
        #expect(model.phase == ready)
        #expect(await service.matrixCopies.count == 1)
        #expect(await service.saves == 1)
    }

    @Test("Looking twice at once makes one key")
    func twoScreensMakeOneKey() async throws {
        let keychain = MemoryKeychain()
        let (model, service, _) = try setUp(keychain)
        async let first: Void = model.load()
        async let second: Void = model.load()
        async let third: Void = model.settle()
        _ = await (first, second, third)
        #expect(await service.saves == 1)
        #expect(try keychain.names().count == 1)
    }

    @Test("A key the Keychain won't keep is never used", arguments: [true, false])
    func anUnkeptKeyIsNeverUsed(refuses: Bool) async throws {
        let keychain = MemoryKeychain()
        keychain.refuses = refuses
        keychain.forgets = !refuses
        let (model, service, content) = try setUp(keychain)
        await model.load()
        #expect(model.phase == .notSetUp)
        #expect(model.notice != nil)
        #expect(!model.isKeyHere)
        #expect(await service.stored == nil)
        #expect(await content.joined == nil)
        #expect(await content.owner == nil)
    }

    @Test("A save that failed is tried again with the same key")
    func aFailedSaveKeepsItsKey() async throws {
        let keychain = MemoryKeychain()
        let (model, service, content) = try setUp(keychain)
        await service.fail(save: .offline)
        await model.load()
        #expect(model.phase == .notSetUp)
        #expect(model.notice == AccountError.offline.message)
        #expect(await content.owner == nil)
        let first = try #require(await model.savedKey())
        await service.fail()
        await model.settle()
        #expect(model.phase == ready)
        #expect(await model.savedKey() == first)
        let upfirst = try #require(await service.stored)
        #expect(upfirst.opens(with: first))
        #expect(try keychain.names().count == 1)
    }

    @Test("If another device set up first, this one waits for that key instead of replacing it")
    func losingTheRaceAsks() async throws {
        let (model, service, content) = try setUp()
        let other = try KeyBackup.seal(try ContentRootKey.generate(), with: try RecoveryKey.generate())
        await service.setRaceWinner(other)
        await model.load()
        #expect(model.phase == .needsKey)
        #expect(await service.stored == other)
        #expect(await content.joined == nil)
        #expect(!model.isKeyHere, "the one it made opens nothing")
        #expect(await model.savedKey() == nil)
    }

    @Test("A new phone that iCloud Keychain brought the key to opens by itself")
    func aNewPhoneJoinsAlone() async throws {
        let keychain = MemoryKeychain()
        let (old, service, oldContent) = try setUp(keychain)
        await old.load()
        let content = FakeContentKeys(key: try ContentRootKey.generate())
        let new = device(service, content, keychain)
        await new.accountSignedIn()
        await new.joinIfPossible()
        #expect(await content.key == (await oldContent.key))
        #expect(await content.joined == (await service.stored)?.fingerprint)
        #expect(new.hasJustJoined && new.isKeyHere)
        #expect(!old.hasJustJoined)
        #expect(!new.remindsToCopy, "only the phone that made the key asks")
        #expect(await service.saves == 1)
    }

    @Test("The key can arrive after the sign-in")
    func theKeyArrivesLater() async throws {
        let keychain = MemoryKeychain()
        let (old, service, _) = try setUp(keychain)
        await old.load()
        let key = try #require(await old.savedKey())
        let late = MemoryKeychain()
        let new = device(service, FakeContentKeys(key: try ContentRootKey.generate()), late)
        await new.load()
        #expect(new.phase == .needsKey)
        try SavedRecoveryKeys(store: late).save(key, account: "user-1", username: "mckayclemens", madeAt: nil)
        await new.settle()
        #expect(new.phase == ready)
    }

    @Test("Someone else's key in the Keychain opens nothing, and isn't shown as this account's")
    func anotherAccountsKeyIsNotUsed() async throws {
        let keychain = MemoryKeychain()
        let (_, service, content) = try setUp()
        let recovery = try RecoveryKey.generate(), planted = try RecoveryKey.generate()
        await service.set(stored: try KeyBackup.seal(try ContentRootKey.generate(), with: recovery))
        let saved = SavedRecoveryKeys(store: keychain)
        try saved.save(planted, account: "user-1", username: "mckayclemens", madeAt: .now)
        try saved.save(recovery, account: "user-2", username: "priya", madeAt: .now)
        let model = device(service, content, keychain)
        await model.load()
        #expect(model.phase == .needsKey)
        #expect(await model.savedKey() == nil)
        #expect(await content.adopted.isEmpty)
        #expect(await service.resetKey == nil)
        await model.enter(recovery.encoded)
        #expect(model.phase == ready)
        #expect(await model.savedKey() == recovery)
        #expect(saved.named(SavedRecoveryKeys.name("user-1", planted), account: "user-1") == nil, "keys that open nothing are cleared")
        #expect(saved.named(SavedRecoveryKeys.name("user-1", recovery), account: "user-1") == recovery)
        #expect(saved.named(SavedRecoveryKeys.name("user-2", recovery), account: "user-2") == recovery, "another account's are left alone")
    }

    @Test("Typing the key keeps it, so it isn't asked for again")
    func aTypedKeyIsKept() async throws {
        let (model, service, _) = try setUp()
        let recovery = try RecoveryKey.generate()
        await service.set(stored: try KeyBackup.seal(try ContentRootKey.generate(), with: recovery))
        await model.load()
        await model.enter(recovery.encoded)
        #expect(await model.savedKey() == recovery)
        #expect(!model.remindsToCopy, "they have it already")
    }

    @Test("A device that joined before keys were kept is left as it is, and checking the key keeps it")
    func anOlderDeviceIsLeftAlone() async throws {
        let (model, service, content) = try setUp()
        let recovery = try RecoveryKey.generate()
        let backup = try KeyBackup.seal(await content.key, with: recovery)
        await service.set(stored: backup)
        await content.setJoined(backup.fingerprint)
        await content.setOwner("user-1")
        await model.load()
        #expect(model.phase == ready)
        #expect(!model.isKeyHere && !model.remindsToCopy)
        #expect(await model.keepTyped("invalid") == nil)
        #expect(await model.keepTyped(try RecoveryKey.generate().encoded) == nil)
        #expect(!model.isKeyHere)
        #expect(await model.keepTyped(recovery.encoded) == true)
        #expect(await model.savedKey() == recovery)
        #expect(await service.saves == 0)
    }

    @Test("A right key that can't be kept says so")
    func aTypedKeyThatIsNotKeptSaysSo() async throws {
        let keychain = MemoryKeychain()
        let (model, service, content) = try setUp(keychain)
        let recovery = try RecoveryKey.generate()
        let backup = try KeyBackup.seal(await content.key, with: recovery)
        await service.set(stored: backup)
        await content.setJoined(backup.fingerprint)
        await model.load()
        keychain.refuses = true
        #expect(await model.keepTyped(recovery.encoded) == false)
        #expect(!model.isKeyHere)
    }

    @Test("A new phone never puts back a missing backup, even with the key: it doesn't have what the backup locked")
    func aNewPhoneNeverReplacesALostBackup() async throws {
        let keychain = MemoryKeychain()
        let (old, service, oldContent) = try setUp(keychain)
        await old.load()
        await service.setUploaded()
        await service.set(stored: nil)
        let content = FakeContentKeys(key: try ContentRootKey.generate())
        let new = device(service, content, keychain)
        await new.load()
        #expect(new.phase == .notSetUp && new.isBackupMissing)
        await new.makeKey()
        #expect(await service.stored == nil)
        #expect(await service.saves == 1)
        await old.load()
        await new.load()
        #expect(new.phase == ready)
        #expect(await content.key == (await oldContent.key))
    }

    @Test("A key from another device's failed try never stands in for the one that was used")
    func aLaterKeyNeverReplacesTheUsedOne() async throws {
        let keychain = MemoryKeychain()
        let (model, service, _) = try setUp(keychain)
        await model.load()
        let key = try #require(await model.savedKey()), other = try RecoveryKey.generate()
        try SavedRecoveryKeys(store: keychain).save(other, account: "user-1", username: "mckayclemens", madeAt: .distantFuture)
        #expect(model.savedKey(username: "mckayclemens") == key)
        await service.set(stored: nil)
        await model.load()
        let upkey = try #require(await service.stored)
        #expect(upkey.opens(with: key))
    }

    @Test("Signing out in the middle leaves nothing of the first account's under the next")
    func signingOutInTheMiddleStopsTheWork() async throws {
        let keychain = MemoryKeychain()
        let (model, service, content) = try setUp(keychain)
        await service.setBeforeSaving { [service] in
            await service.set(account: "user-2")
            await model.accountSignedOut()
        }
        await model.load()
        #expect(await service.stored == nil)
        #expect(await service.resetKey == nil)
        #expect(await content.owner == nil)
        #expect(await content.joined == nil)
        #expect(!model.isKeyHere && model.phase == .checking && model.notice == nil)
        await service.setBeforeSaving {}
        await model.accountSignedIn()
        await model.load()
        #expect(model.phase == ready)
        #expect(await content.owner == "user-2")
        let first = try #require(model.savedKey(username: "mckayclemens"))
        let upfirst = try #require(await service.stored)
        #expect(upfirst.opens(with: first))
    }

    @Test("A Matrix copy that didn't get there is tried again after a relaunch")
    func aMissingCopyIsTriedAgain() async throws {
        let marks = UserDefaults(suiteName: "test.\(UUID().uuidString)")!, keychain = MemoryKeychain()
        let (model, service, content) = try setUp(keychain, marks: marks)
        await model.joinIfPossible()
        let next = device(service, content, keychain, marks: marks)
        await next.settle()
        #expect(await service.matrixCopies.count == 1)
        let after = device(service, content, keychain, marks: marks)
        await after.settle()
        #expect(await service.matrixCopies.count == 1, "once it's there, that's that")
    }

    @Test("When the servers lose the backup, a joined device never makes a new key by itself")
    func aLostBackupIsNotReplaced() async throws {
        let (model, service, content) = try setUp()
        await content.setOwner("user-1")
        await content.setJoined("0123456789abcdef0123456789abcdef")
        await model.load()
        #expect(model.phase == .notSetUp)
        #expect(await service.stored == nil)
        await model.makeKey()
        #expect(model.phase == ready)
        #expect(await service.stored != nil)
    }

    @Test("When the servers lose the backup and the key is here, the same key goes back up")
    func aLostBackupIsRestored() async throws {
        let (model, service, _) = try setUp()
        await model.load()
        let key = try #require(await model.savedKey())
        await service.set(stored: nil)
        await model.load()
        #expect(model.phase == ready)
        #expect(await model.savedKey() == key)
        let upkey = try #require(await service.stored)
        #expect(upkey.opens(with: key))
    }

    @Test("The reminder to keep a copy goes for good, and never follows someone else in")
    func theReminderGoes() async throws {
        let marks = UserDefaults(suiteName: "test.\(UUID().uuidString)")!, keychain = MemoryKeychain()
        let (model, service, content) = try setUp(keychain, marks: marks)
        await model.load()
        #expect(model.remindsToCopy)
        let next = device(service, content, keychain, marks: marks)
        await next.load()
        #expect(next.remindsToCopy, "it's still due after a relaunch")
        next.settleCopy()
        #expect(!next.remindsToCopy)
        let after = device(service, content, keychain, marks: marks)
        await after.load()
        #expect(!after.remindsToCopy)
    }

    @Test("A changed password clears the reset key on the server, and this device puts it back")
    func aNewPasswordRenewsTheResetKey() async throws {
        let (model, service, _) = try setUp()
        await model.load()
        let onFile = try #require(await service.resetKey)
        await service.clearResetKey()
        await model.passwordChanged()
        #expect(await service.resetKey == onFile)
        #expect(model.canResetPassword == true)
    }

    @Test("An older sign-in offers enrollment only until fresh proof registers this backup")
    func enrollAfterProof() async throws {
        let (model, service, _) = try setUp(MemoryKeychain())
        await service.requireProof()
        await model.load()
        #expect(model.offersResetEnrollment)
        #expect(await service.resetKey == nil)
        do {
            try await model.enrollReset { _, _ in throw AccountError.wrongPassword }
            Issue.record("Accepted an incorrect password")
        } catch AccountError.wrongPassword {}
        #expect(model.offersResetEnrollment)
        let recovery = try #require(await model.savedKey())
        let expected = try PasswordResetKey(recovery).publicKey
        try await model.enrollReset { owner, key in
            #expect(owner == "user-1")
            #expect(key == expected)
            await service.setResetKey(key)
            return true
        }
        #expect(!model.offersResetEnrollment)
        #expect(model.canResetPassword == true)
        await model.accountSignedOut()
        #expect(!model.offersResetEnrollment)
    }

    @Test("A different reset key already on file is told apart")
    func aStrangeResetKeyIsNoticed() async throws {
        let (model, service, _) = try setUp()
        _ = try await service.setPasswordResetKey(String(repeating: "ab", count: 32), for: "user-1")
        await model.load()
        #expect(model.phase == ready)
        #expect(model.canResetPassword == false)
    }

    @Test("Signing out leaves the key in the Keychain and shows nothing of it")
    func signingOutKeepsTheKey() async throws {
        let keychain = MemoryKeychain()
        let (model, service, _) = try setUp(keychain)
        await model.load()
        let key = try #require(await model.savedKey())
        await service.set(account: nil)
        await model.accountSignedOut()
        #expect(!model.isKeyHere && !model.remindsToCopy)
        #expect(await model.savedKey() == nil)
        #expect(model.savedKey(username: "mckayclemens") == key, "someone who forgot their password can use it")
        #expect(model.savedKey(username: "priya") == nil)
    }

    @Test("The date of the last backup is a real one")
    func theBackupDateIsReal() async throws {
        let (model, service, content) = try setUp()
        await model.load()
        let savedAt = try #require(model.lastBackup)
        await service.setMatrixWorks(false)
        await model.load()
        #expect(model.lastBackup == savedAt)
        let reopened = BackupModel(service: service, content: content)
        await reopened.load()
        #expect(reopened.lastBackup == .distantPast)
    }

    @Test("Without Matrix, the backup is still saved and the screen says so")
    func matrixDownStillSaves() async throws {
        let (model, service, _) = try setUp()
        await service.setMatrixWorks(false)
        await model.load()
        #expect(model.phase == .ready(BackupCopies(supabase: true, matrix: false)))
        #expect(await service.stored != nil)
    }

    @Test("The Matrix copy is retried each time the screen opens")
    func matrixCopyRetries() async throws {
        let (model, service, content) = try setUp()
        let backup = try KeyBackup.seal(try ContentRootKey.generate(), with: try RecoveryKey.generate())
        await service.set(stored: backup)
        await content.setJoined(backup.fingerprint)
        await model.load()
        #expect(model.phase == .ready(BackupCopies(supabase: true, matrix: true)))
        #expect(await service.matrixCopies.count == 1)
    }

    @Test("A second device is asked for the key, and takes on the shared content key")
    func secondDeviceJoins() async throws {
        let (model, service, content) = try setUp()
        let shared = try ContentRootKey.generate()
        let recovery = try RecoveryKey.generate()
        let backup = try KeyBackup.seal(shared, with: recovery)
        await service.set(stored: backup)
        await model.load()
        #expect(model.phase == .needsKey)
        await model.enter(recovery.encoded)
        #expect(model.phase == .ready(BackupCopies(supabase: true, matrix: true)))
        #expect(await content.adopted == [shared])
        #expect(await content.joined == backup.fingerprint)
    }

    @Test("The wrong recovery key touches nothing")
    func wrongKeyTouchesNothing() async throws {
        let (model, service, content) = try setUp()
        await service.set(stored: try KeyBackup.seal(try ContentRootKey.generate(), with: try RecoveryKey.generate()))
        await model.load()
        await model.enter(try RecoveryKey.generate().encoded)
        #expect(model.phase == .needsKey)
        #expect(model.notice?.contains("not the recovery key") == true)
        #expect(await content.adopted.isEmpty)
        #expect(await content.joined == nil)
    }

    @Test("Garbage isn't treated as a key")
    func garbageEntryIsRefused() async throws {
        let (model, service, content) = try setUp()
        await service.set(stored: try KeyBackup.seal(try ContentRootKey.generate(), with: try RecoveryKey.generate()))
        await model.load()
        await model.enter("hello")
        #expect(model.notice != nil)
        #expect(await content.adopted.isEmpty)
    }

    @Test("A move that fails doesn't count as joined, so it can be tried again")
    func failedMoveCanRetry() async throws {
        let (model, service, content) = try setUp()
        let recovery = try RecoveryKey.generate()
        await service.set(stored: try KeyBackup.seal(try ContentRootKey.generate(), with: recovery))
        await content.failAdopting()
        await model.load()
        await model.enter(recovery.encoded)
        #expect(model.phase == .needsKey)
        #expect(model.notice != nil)
        #expect(await content.joined == nil)
    }

    @Test("Items that couldn't move are reported, not hidden")
    func unreadableItemsAreReported() async throws {
        let (model, service, content) = try setUp()
        let recovery = try RecoveryKey.generate()
        await service.set(stored: try KeyBackup.seal(try ContentRootKey.generate(), with: recovery))
        await content.setReport(KeyMoveReport(moved: 4, unreadable: 2))
        await model.load()
        await model.enter(recovery.encoded)
        #expect(model.notice?.contains("2 items") == true)
    }

    @Test("When the backup can't be checked, nothing assumes it's missing")
    func unavailableIsNotNotSetUp() async throws {
        let (model, service, _) = try setUp()
        await service.fail(fetch: .offline)
        await model.load()
        #expect(model.phase == .unavailable)
    }

    @Test("A joined device isn't asked again")
    func joinedDeviceIsReady() async throws {
        let (model, service, content) = try setUp()
        let backup = try KeyBackup.seal(try ContentRootKey.generate(), with: try RecoveryKey.generate())
        await service.set(stored: backup)
        await content.setJoined(backup.fingerprint)
        await model.load()
        #expect(model.phase == .ready(BackupCopies(supabase: true, matrix: true)))
    }

    @Test("A device joined to an old backup is asked again, not treated as current")
    func staleJoinIsAskedAgain() async throws {
        let (model, service, content) = try setUp()
        await service.set(stored: try KeyBackup.seal(try ContentRootKey.generate(), with: try RecoveryKey.generate()))
        await content.setJoined("0123456789abcdef0123456789abcdef")
        await model.load()
        #expect(model.phase == .needsKey)
    }

    @Test("Another account can't lock this device's key into its own backup")
    func anotherAccountCannotTakeTheKey() async throws {
        let (model, service, content) = try setUp()
        await content.setSealedContent(true)
        await content.setOwner("user-1")
        await service.set(account: "user-2")
        await model.load()
        #expect(model.phase == .otherAccount)
        #expect(await service.stored == nil)
    }

    @Test("Another account's recovery key can't move this device's content")
    func anotherAccountCannotMoveContent() async throws {
        let (model, service, content) = try setUp()
        let recovery = try RecoveryKey.generate()
        await service.set(stored: try KeyBackup.seal(try ContentRootKey.generate(), with: recovery))
        await model.load()
        await content.setOwner("user-1")
        await service.set(account: "user-2")
        await model.enter(recovery.encoded)
        #expect(model.phase == .otherAccount)
        #expect(await content.adopted.isEmpty)
    }

    @Test("A swapped backup with the same ID isn't treated as joined, or pushed over the good copy")
    func swappedBackupIsNotTrusted() async throws {
        let (model, service, content) = try setUp()
        let recovery = try RecoveryKey.generate()
        let good = try KeyBackup.seal(try ContentRootKey.generate(), with: recovery)
        let other = try KeyBackup.seal(try ContentRootKey.generate(), with: recovery)
        await content.setJoined(good.fingerprint)
        await service.set(stored: KeyBackup(keyID: good.keyID, check: good.check, secret: other.secret))
        await model.load()
        #expect(model.phase == .needsKey)
        #expect(await service.matrixCopies.isEmpty)
    }

    @Test("A backup found only on Matrix is put back in Supabase, and the screen tells the truth if not")
    func missingSupabaseCopyIsRestored() async throws {
        let (model, service, content) = try setUp()
        let backup = try KeyBackup.seal(try ContentRootKey.generate(), with: try RecoveryKey.generate())
        await service.set(stored: backup, inSupabase: false)
        await content.setJoined(backup.fingerprint)
        await model.load()
        #expect(model.phase == .ready(BackupCopies(supabase: true, matrix: true)))
        #expect(await service.supabaseRestoreCount == 1)

        await service.setSupabaseRestores(false)
        await model.load()
        #expect(model.phase == .ready(BackupCopies(supabase: false, matrix: true)))
    }

    @Test("An old install takes its signed-in account at launch, so a later sign-in can't claim it")
    func launchSettlesAnExistingInstall() async throws {
        let (model, service, content) = try setUp()
        await content.setSealedContent(true)
        await model.settleDevice()
        #expect(await content.owner == "user-1")
        await service.set(account: "user-2")
        await model.settleDevice()
        await model.load()
        #expect(model.phase == .otherAccount)
    }

    @Test("A fresh sign-in on a device with someone's content has to answer whether it's theirs")
    func unclaimedContentIsAskedAbout() async throws {
        let (model, service, content) = try setUp()
        await service.set(account: nil)
        await model.settleDevice()
        await content.setSealedContent(true)
        await service.set(account: "user-2")
        await model.accountSignedIn()
        #expect(await content.owner == nil)
        await model.load()
        #expect(model.phase == .confirmingOwnership)
    }

    @Test("Saying it isn't yours touches nothing")
    func decliningClaimsNothing() async throws {
        let (model, _, content) = try setUp()
        await content.setSealedContent(true)
        await model.load()
        model.declineOwnership()
        #expect(model.phase == .otherAccount)
        #expect(await content.owner == nil)
    }

    @Test("Saying it's yours claims nothing until there's a backup, because an answer can be wrong")
    func confirmingClaims() async throws {
        let (model, _, content) = try setUp()
        await content.setSealedContent(true)
        await model.load()
        await content.setRootKeyMissing()
        await model.confirmOwnership()
        #expect(await content.owner == nil)
        #expect(model.phase == .notSetUp)
    }

    @Test("One account's yes doesn't carry over to the next account on this device")
    func ownershipAnswerBelongsToOneAccount() async throws {
        let (model, service, content) = try setUp()
        await content.setSealedContent(true)
        await model.load()
        await service.fail(save: .offline)
        await model.confirmOwnership()
        await service.set(account: "user-2")
        await model.load()
        #expect(model.phase == .confirmingOwnership)
    }

    @Test("Only the account that owns the device's key counts as its owner")
    func deviceOwner() async throws {
        let (model, service, content) = try setUp()
        var changes = 0
        model.onOwnerChanged = { changes += 1 }
        #expect(await model.deviceOwner() == nil)

        await model.accountSignedIn()
        #expect(changes == 1)
        #expect(await model.deviceOwner() == "user-1")

        await service.set(account: "user-2")
        #expect(await model.deviceOwner() == nil)
        await service.set(account: nil)
        await model.accountSignedOut()
        #expect(changes == 2)
        #expect(await model.deviceOwner() == nil)
        #expect(try await content.keyOwner() == "user-1")
    }

    @Test("An empty device simply belongs to whoever signs in")
    func emptyDeviceIsClaimedAtSignIn() async throws {
        let (model, _, content) = try setUp()
        await model.accountSignedIn()
        #expect(await content.owner == "user-1")
    }

    @Test("A device that already has an owner isn't reassigned by a sign-in")
    func signInDoesNotReassign() async throws {
        let (model, service, content) = try setUp()
        await content.setOwner("user-1")
        await service.set(account: "user-2")
        await model.accountSignedIn()
        #expect(await content.owner == "user-1")
    }

    @Test("A failed join leaves no claim on the device")
    func failedJoinClaimsNothing() async throws {
        let (model, service, content) = try setUp()
        let recovery = try RecoveryKey.generate()
        await service.set(stored: try KeyBackup.seal(try ContentRootKey.generate(), with: recovery))
        await content.failAdopting()
        await model.load()
        await model.enter(recovery.encoded)
        #expect(await content.owner == nil)
    }

    @Test("Joining a backup found only on Matrix puts the Supabase copy back")
    func joiningFromMatrixRestoresSupabase() async throws {
        let (model, service, _) = try setUp()
        let recovery = try RecoveryKey.generate()
        await service.set(stored: try KeyBackup.seal(try ContentRootKey.generate(), with: recovery), inSupabase: false)
        await model.load()
        await model.enter(recovery.encoded)
        #expect(await service.supabaseRestoreCount == 1)
    }

    @Test("Signed out, nothing assumes anything")
    func signedOutIsUnavailable() async throws {
        let (model, service, _) = try setUp()
        await service.set(account: nil)
        await model.load()
        #expect(model.phase == .unavailable)
    }

    @Test("The wrong account on a device with content can prove it's theirs with their recovery key")
    func recoveryKeyReclaimsADevice() async throws {
        let (model, service, content) = try setUp()
        let recovery = try RecoveryKey.generate()
        let shared = await content.key
        let backup = try KeyBackup.seal(shared, with: recovery)
        await content.setOwner("test-account")
        await content.setSealedContent(true)
        await service.set(stored: backup)
        await model.load()
        #expect(model.phase == .otherAccount)
        #expect(model.canProveOwnership)
        await model.proveOwnership(recovery.encoded)
        #expect(await content.owner == "user-1")
        #expect(await content.joined == backup.fingerprint)
        #expect(model.phase == .ready(BackupCopies(supabase: true, matrix: true)))
    }

    @Test("A recovery key that doesn't open the content changes nothing")
    func wrongProofChangesNothing() async throws {
        let (model, service, content) = try setUp()
        let recovery = try RecoveryKey.generate()
        await content.setOwner("test-account")
        await content.setSealedContent(true)
        await service.set(stored: try KeyBackup.seal(try ContentRootKey.generate(), with: recovery))
        await model.load()
        await model.proveOwnership(recovery.encoded)
        #expect(await content.owner == "test-account")
        #expect(await content.adopted.isEmpty)
        #expect(model.notice != nil)
    }

    @Test("A key that isn't this account's says so, and touches nothing")
    func strangerKeyIsRefusedByName() async throws {
        let (model, service, content) = try setUp()
        await content.setOwner("test-account")
        await content.setSealedContent(true)
        await service.set(stored: try KeyBackup.seal(try ContentRootKey.generate(), with: try RecoveryKey.generate()))
        await model.load()
        await model.proveOwnership(try RecoveryKey.generate().encoded)
        #expect(model.notice?.contains("not the recovery key") == true)
        #expect(await content.owner == "test-account")
    }

    @Test("Without a backup of its own, the other account has nothing to prove with")
    func noBackupNoProof() async throws {
        let (model, _, content) = try setUp()
        await content.setOwner("test-account")
        await content.setSealedContent(true)
        await model.load()
        #expect(model.phase == .otherAccount)
        #expect(!model.canProveOwnership)
    }

    @Test("An empty device passes to the next account with a new key")
    func emptyDevicePassesOn() async throws {
        let (model, _, content) = try setUp()
        let old = await content.key
        await content.setOwner("old-account")
        await model.load()
        #expect(model.phase == ready)
        #expect(await content.owner == "user-1")
        #expect(await content.resets == 1)
        #expect(await content.key != old)
    }

    @Test("A device with content is never reset for a new account")
    func contentIsNeverReset() async throws {
        let (model, _, content) = try setUp()
        await content.setOwner("old-account")
        await content.setSealedContent(true)
        await model.load()
        #expect(await content.resets == 0)
    }

    @Test("An owner that never joined can release the device, and it asks again")
    func ownerCanRelease() async throws {
        let (model, service, content) = try setUp()
        await content.setOwner("user-1")
        await content.setSealedContent(true)
        await service.fail(save: .offline)
        await model.load()
        #expect(model.canRelease)
        await model.release()
        #expect(await content.owner == nil)
        #expect(model.phase == .confirmingOwnership)
    }

    @Test("Once joined, a device can't be released")
    func joinedDeviceCannotRelease() async throws {
        let (model, service, content) = try setUp()
        let backup = try KeyBackup.seal(try ContentRootKey.generate(), with: try RecoveryKey.generate())
        await content.setOwner("user-1")
        await service.set(stored: backup)
        await content.setJoined(backup.fingerprint)
        await model.load()
        #expect(!model.canRelease)
    }

    @Test("Signing in ends the first-launch rule, so a relaunch can't claim for this session")
    func signInEndsTheFirstLaunchRule() async throws {
        let (model, service, content) = try setUp()
        await content.setSealedContent(true)
        await service.set(account: "user-2")
        await model.accountSignedIn()
        await model.settleDevice()
        #expect(await content.owner == nil)
    }

    @Test("With content but no key, setup says so instead of offering a retry that can't work")
    func missingKeySaysSo() async throws {
        let (model, service, content) = try setUp()
        await content.setRootKeyMissing()
        await model.load()
        #expect(model.phase == .notSetUp)
        #expect(await service.stored == nil)
        #expect(await content.owner == nil)
        #expect(model.notice?.contains("not the key") == true)
    }

    @Test("Replacing the recovery key verifies the old key signature, reads back the new backup, and swaps Matrix")
    func replaceKeyRotatesAtomically() async throws {
        let keychain = MemoryKeychain()
        let (model, service, content) = try setUp(keychain)
        let own = await content.key
        await model.load()
        let oldBackup = try #require(await service.stored)
        let oldKey = try #require(await model.savedKey())
        let fetchesBefore = await service.fetchCalls
        model.settleCopy()
        #expect(!model.remindsToCopy)

        let result = await model.replaceKey()
        #expect(result == .replaced(matrixUpdated: true))

        let newBackup = try #require(await service.stored)
        let newKey = try #require(await model.savedKey())
        #expect(await service.fetchCalls == fetchesBefore + 1)
        #expect(newBackup.keyID != oldBackup.keyID)
        #expect(newKey.encoded != oldKey.encoded)
        #expect(try newBackup.open(with: newKey) == own)
        #expect(!newBackup.opens(with: oldKey))
        #expect(await content.joined == newBackup.fingerprint)
        #expect(await service.resetKey == (try PasswordResetKey(newKey).publicKey))
        #expect(await service.twoFactorResetKey == (try TwoFactorResetKey(newKey).publicKey))
        #expect(await service.matrixReplacements.count == 1)
        #expect(await service.matrixReplacements.first?.replacing == oldBackup.keyID)
        #expect(await service.matrixReplacements.first?.backup.keyID == newBackup.keyID)
        #expect(model.remindsToCopy)
        #expect(try keychain.names().count == 1)
    }

    @Test("A lost response after server commit reconciles via readback without losing the working key")
    func replaceKeyLostResponseReconciles() async throws {
        let keychain = MemoryKeychain()
        let (model, service, content) = try setUp(keychain)
        let own = await content.key
        await model.load()
        let oldBackup = try #require(await service.stored)

        await service.setFinishThrowsAfterCommit(true)
        let result = await model.replaceKey()
        #expect(result == .replaced(matrixUpdated: true))

        let newBackup = try #require(await service.stored)
        let newKey = try #require(await model.savedKey())
        #expect(newBackup.keyID != oldBackup.keyID)
        #expect(try newBackup.open(with: newKey) == own)
        #expect(try keychain.names().count == 1)
    }

    @Test("An uncertain outcome when readback fails retains BOTH keys and never falsely says nothing changed")
    func replaceKeyUncertainKeepsBothKeys() async throws {
        let keychain = MemoryKeychain()
        let (model, service, content) = try setUp(keychain)
        let own = await content.key
        await model.load()
        let oldBackup = try #require(await service.stored)

        await service.setFinishThrowsAfterCommit(true)
        await service.fail(fetch: .offline)
        let result = await model.replaceKey()
        if case .failed(let message) = result {
            #expect(message.contains("Both keys are kept"))
            #expect(!message.contains("Nothing changed"))
        } else {
            Issue.record("Expected uncertain failure, got \(result)")
        }
        // Both old and new recovery keys MUST remain in Keychain until verified.
        #expect(try keychain.names().count == 2)

        // Once the server is reachable again, load() picks the committed backup's key, cleans up the old one,
        // and rotates Matrix off the old backup key using the persisted replacement marker.
        await service.fail(fetch: nil)
        await model.load()
        let liveBackup = try #require(await service.stored)
        let liveKey = try #require(await model.savedKey())
        #expect(try liveBackup.open(with: liveKey) == own)
        #expect(try keychain.names().count == 1)
        #expect(model.phase == ready)
        #expect(await service.matrixReplacements.count == 1)
        #expect(await service.matrixReplacements.first?.replacing == oldBackup.keyID)
        #expect(await service.matrixReplacements.first?.backup.keyID == liveBackup.keyID)
    }

    @Test("A server reporting replaced without matching readback retains BOTH keys")
    func replaceKeyBadReadbackKeepsBothKeys() async throws {
        let keychain = MemoryKeychain()
        let (model, service, _) = try setUp(keychain)
        await model.load()
        let oldKey = try #require(await model.savedKey())
        await service.setFinishReplaceOutcome(.replaced)
        let result = await model.replaceKey()
        if case .failed(let message) = result {
            #expect(message.contains("Both keys are kept"))
        } else {
            Issue.record("Expected failed verification, got \(result)")
        }
        #expect(try keychain.names().count == 2)

        // When readback on reload still shows the old backup, it stays on the old key and clears the stale replacement marker.
        await model.load()
        #expect(await model.savedKey() == oldKey)
        #expect(try keychain.names().count == 1)
        #expect(await service.matrixReplacements.isEmpty)
        #expect(model.phase == ready)
    }

    @Test("A failed begin keeps the old key, backup, and reset credential untouched")
    func replaceKeyFailureKeepsOldKey() async throws {
        let keychain = MemoryKeychain()
        let (model, service, _) = try setUp(keychain)
        await model.load()
        let oldBackup = try #require(await service.stored)
        let oldKey = try #require(await model.savedKey())
        let oldReset = await service.resetKey

        await service.setBeginReplaceError(.recoveryReplacementUnavailable)
        let result = await model.replaceKey()
        #expect(result == .failed(AccountError.recoveryReplacementUnavailable.message))
        #expect(await service.stored == oldBackup)
        #expect(await model.savedKey() == oldKey)
        #expect(await service.resetKey == oldReset)
        #expect(model.matchesSavedCopy(oldKey.encoded))
        #expect(try keychain.names().count == 1)
    }

    @Test("A refused signature drops the candidate and keeps the old key untouched")
    func replaceKeyRefusedSignatureKeepsOldKey() async throws {
        let keychain = MemoryKeychain()
        let (model, service, _) = try setUp(keychain)
        await model.load()
        let oldBackup = try #require(await service.stored)
        let oldKey = try #require(await model.savedKey())
        let stranger = try PasswordResetKey(try RecoveryKey.generate()).publicKey
        await service.setResetKey(stranger)

        let result = await model.replaceKey()
        #expect(result == .failed("Your current recovery key couldn’t be verified. Nothing changed."))
        #expect(await service.stored == oldBackup)
        #expect(await model.savedKey() == oldKey)
        #expect(try keychain.names().count == 1)
    }

    @Test("Two-factor accounts must supply a fresh code before replacing the recovery key")
    func replaceKeyRequiresFreshCodeThenSucceeds() async throws {
        let keychain = MemoryKeychain()
        let (model, service, _) = try setUp(keychain)
        await model.load()
        let oldBackup = try #require(await service.stored)
        let oldKey = try #require(await model.savedKey())

        await service.setFinishReplaceOutcome(.freshCodeNeeded)
        let first = await model.replaceKey()
        #expect(first == .needsCode)
        #expect(await service.stored == oldBackup)
        #expect(await model.savedKey() == oldKey)
        #expect(try keychain.names().count == 1)

        var provedCode: String?
        let second = await model.replaceKey(twoFactorCode: "123456") { code in
            provedCode = code
            await service.setFinishReplaceOutcome(nil)
        }
        #expect(provedCode == "123456")
        #expect(second == .replaced(matrixUpdated: true))
        #expect(await service.stored?.keyID != oldBackup.keyID)
    }

    @Test("A race conflict drops the candidate key and loads the winning backup")
    func replaceKeyConflictReloads() async throws {
        let keychain = MemoryKeychain()
        let (model, service, _) = try setUp(keychain)
        await model.load()
        let oldKey = try #require(await model.savedKey())

        await service.setFinishReplaceOutcome(.conflict)
        let result = await model.replaceKey()
        #expect(result == .failed("Your recovery key was already changed on another device."))
        #expect(await model.savedKey() == oldKey)
        #expect(try keychain.names().count == 1)
    }

    @Test("A pending Matrix swap retries with the previous key ID on the next load")
    func replaceKeyRetriesMatrixSwap() async throws {
        let keychain = MemoryKeychain()
        let (model, service, _) = try setUp(keychain)
        await model.load()
        let oldBackup = try #require(await service.stored)

        await service.setReplaceMatrixWorks(false)
        let result = await model.replaceKey()
        #expect(result == .replaced(matrixUpdated: false))
        #expect(model.phase == .ready(BackupCopies(supabase: true, matrix: false)))
        #expect(await service.matrixReplacements.count == 1)

        await service.setReplaceMatrixWorks(true)
        await model.load()
        #expect(model.phase == ready)
        #expect(await service.matrixReplacements.count == 2)
        #expect(await service.matrixReplacements.last?.replacing == oldBackup.keyID)
    }

    @Test("A second replacement while Matrix still waits for the first is refused until Matrix catches up")
    func replaceKeyRefusesSecondWhileMatrixPendingThenSucceeds() async throws {
        let keychain = MemoryKeychain()
        let (model, service, _) = try setUp(keychain)
        await model.load()
        let backupA = try #require(await service.stored)

        // Replace A -> B while Matrix is offline.
        await service.setReplaceMatrixWorks(false)
        let first = await model.replaceKey()
        #expect(first == .replaced(matrixUpdated: false))
        let backupB = try #require(await service.stored)
        #expect(backupB.keyID != backupA.keyID)
        let keyB = try #require(await model.savedKey())

        // Attempt B -> C while Matrix is still offline: refused, backup stays B, marker stays A -> B.
        let callsBefore = await service.replaceCalls
        let blocked = await model.replaceKey()
        #expect(blocked == .failed("Totality is still updating your last recovery key. Try again when you're online."))
        #expect(await service.replaceCalls == callsBefore)
        #expect(await service.stored == backupB)
        #expect(await model.savedKey() == keyB)

        // Matrix comes back: trying C first rotates Matrix A -> B, then replaces B -> C on both servers.
        await service.setReplaceMatrixWorks(true)
        let second = await model.replaceKey()
        #expect(second == .replaced(matrixUpdated: true))
        let backupC = try #require(await service.stored)
        #expect(backupC.keyID != backupB.keyID)
        let swaps = await service.matrixReplacements
        #expect(swaps.suffix(2).map { "\($0.replacing)->\($0.backup.keyID)" } == [
            "\(backupA.keyID)->\(backupB.keyID)",
            "\(backupB.keyID)->\(backupC.keyID)",
        ])
        #expect(model.phase == ready)
    }

    @Test("An older account without a reset key registers its old key first, or refuses if another key is on file")
    func replaceKeyRegistersMissingResetKeyOrRefusesMismatch() async throws {
        let keychain = MemoryKeychain()
        let (model, service, _) = try setUp(keychain)
        await service.clearResetKey()
        await model.load()
        let oldKey = try #require(await model.savedKey())
        #expect(await service.resetKey == (try PasswordResetKey(oldKey).publicKey))

        // Simulate a mismatched key on file before replacing.
        let other = try PasswordResetKey(try RecoveryKey.generate()).publicKey
        await service.clearResetKey()
        await service.setResetKey(other)
        let result = await model.replaceKey()
        #expect(result == .failed("Your current recovery key couldn’t be verified. Nothing changed."))
        #expect(await model.savedKey() == oldKey)
    }
}

private extension Data {
    init?(hexString: String) {
        guard hexString.count.isMultiple(of: 2) else { return nil }
        var bytes = Data()
        bytes.reserveCapacity(hexString.count / 2)
        var index = hexString.startIndex
        while index < hexString.endIndex {
            let next = hexString.index(index, offsetBy: 2)
            guard let byte = UInt8(hexString[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        self = bytes
    }
}

@Suite struct MatrixIDTests {
    @Test(arguments: ["", "a b", "../../evil", String(repeating: "G", count: 32), String(repeating: "A", count: 32), String(repeating: "a", count: 31)])
    func refusesBadIDs(id: String) {
        #expect(!MatrixSession.isValidID(id))
    }

    @Test func acceptsARealID() {
        #expect(MatrixSession.isValidID(String(repeating: "a", count: 32)))
    }
}
