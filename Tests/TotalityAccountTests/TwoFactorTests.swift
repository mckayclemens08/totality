import Foundation
import Supabase
import Testing
import TotalityCore
@testable import TotalityAccount

/// Acts like the account server: a password alone never finishes a sign-in once an authenticator is
/// confirmed, and a different recovery key can't be put on file without a fresh code.
private actor FakeTwoFactorServer: AccountService, TwoFactorService {
    static let goodCode = "492017"

    private var username: String?
    private var factors: [String: Bool] = [:]
    private var waiting = false
    private var freshCode = false
    private var resetKey: String?
    /// The authenticators the key was confirmed with. It works for those and no others.
    private var keyFactors: Set<String> = []
    private var refusesKey = false
    private(set) var made = 0
    private(set) var ended = false
    var error: AccountError?
    var isReady = true

    init(username: String? = nil, isOn: Bool = false, resetKey: String? = nil) {
        self.username = username
        self.resetKey = resetKey
        if isOn {
            factors = ["first": true]
            if resetKey != nil { keyFactors = ["first"] }
        }
    }

    var confirmed: [String] { factors.filter(\.value).map(\.key).sorted() }
    var unconfirmed: Int { factors.values.filter { !$0 }.count }
    func fail(_ error: AccountError?) { self.error = error }
    func setReady(_ ready: Bool) { isReady = ready }
    func refuseKey(_ refuses: Bool) { refusesKey = refuses }
    func dropWaiting() { waiting = false }
    /// Another device turned two-factor on, which ends this one's session.
    func endSession() { ended = true }

    private func check(_ code: String) throws {
        if let error { throw error }
        guard code == Self.goodCode else { throw AccountError.wrongCode }
        freshCode = true
    }

    func currentUsername() async -> String? { username }
    func signUp(username: Username, password: String) async throws { self.username = username.value }
    func signIn(username: Username, password: String) async throws {
        if let error { throw error }
        guard confirmed.isEmpty else {
            waiting = true
            throw AccountError.codeNeeded
        }
        self.username = username.value
    }
    func finishSignIn(code: String) async throws {
        guard waiting else { throw AccountError.signInEnded }
        try check(code)
        waiting = false
        username = "mckayclemens"
    }
    func finishSignIn(recoveryKey: RecoveryKey) async throws {
        guard waiting else { throw AccountError.signInEnded }
        if let error { throw error }
        guard let resetKey = await twoFactorResetKey() else { throw AccountError.recoveryKeyNotOnFile }
        guard try TwoFactorResetKey(recoveryKey).publicKey == resetKey else { throw AccountError.wrongRecoveryKey }
        factors = [:]
        waiting = false
        username = "mckayclemens"
    }
    func cancelSignIn() async { waiting = false }
    /// As the SDK does, the saved session goes once the server says it's over.
    func sessionEnded() async -> Bool {
        guard ended, error != .offline else { return false }
        username = nil
        return true
    }
    func registerDevice() async throws {}
    func signOut() async throws -> SignOutResult { username = nil; return .complete }
    func loadProfile() async throws -> Profile { Profile(username: username ?? "") }
    func saveProfile(displayName: String?, bio: String?, links: [String]) async throws {}
    func updatePhoto(_ jpeg: Data?) async throws -> URL? { nil }
    func webPageIsPublished() async throws -> Bool { false }
    func setWebPage(published: Bool) async throws {}
    func lookUpProfile(_ username: Username) async throws -> PublicProfile? { nil }
    func setUpMessagesAccount() async throws -> String { username ?? "" }
    func fetchHomeLayout(deviceKind: String) async throws -> SyncedHomeLayout? { nil }
    func saveHomeLayout(_ layout: SyncedHomeLayout, deviceKind: String) async throws {}

    func signedInAccountID() async -> String? { "user-1" }
    func twoFactorSince() async throws -> Date? {
        if let error { throw error }
        return confirmed.isEmpty ? nil : .distantPast
    }
    func recoveryIsReady() async throws -> Bool { isReady }
    func twoFactorResetKey() async -> String? {
        !confirmed.isEmpty && keyFactors.isSuperset(of: confirmed) ? resetKey : nil
    }
    func setTwoFactorResetKey(_ key: String) async throws {
        if refusesKey { throw AccountError.offline }
        guard !confirmed.isEmpty, freshCode else { throw AccountError.failed }
        resetKey = key
        keyFactors = Set(confirmed)
    }
    func startTwoFactor() async throws -> TwoFactorSetup {
        if let error { throw error }
        factors = factors.filter(\.value)
        made += 1
        factors["new-\(made)"] = false
        return TwoFactorSetup(id: "new-\(made)", key: "JBSWY3DPEHPK3PXP", username: "mckayclemens")
    }
    func cancelTwoFactor(_ setup: TwoFactorSetup) async {
        if factors[setup.id] == false { factors[setup.id] = nil }
    }
    func finishTwoFactor(_ setup: TwoFactorSetup, code: String) async throws {
        try check(code)
        factors[setup.id] = true
    }
    func removeOldAuthenticators() async throws {
        if let error { throw error }
        // "new-1", "new-2" and so on come after "first".
        guard let newest = confirmed.last(where: { $0 != "first" }) ?? confirmed.last else { return }
        factors = [newest: true]
    }
    func proveTwoFactor(code: String) async throws { try check(code) }
    func turnOffTwoFactor(code: String) async throws {
        try check(code)
        factors = [:]
    }
}

@MainActor
@Suite("Turning two-factor on and off")
struct TwoFactorModelTests {
    private struct Parts {
        let model: TwoFactorModel
        let server: FakeTwoFactorServer
        let recovery: RecoveryKey
        let backups: FakeBackupService
        let content: FakeContentKeys
    }

    private func freshMarks() -> UserDefaults { UserDefaults(suiteName: "test.\(UUID().uuidString)")! }

    private func made(isOn: Bool = false, hasBackup: Bool = true) async throws -> Parts {
        let recovery = try RecoveryKey.generate()
        let root = try ContentRootKey.generate()
        let backups = FakeBackupService(), content = FakeContentKeys(key: root)
        if hasBackup {
            let sealed = try KeyBackup.seal(root, with: recovery)
            await backups.set(stored: sealed)
            await content.setJoined(sealed.fingerprint)
            await content.setOwner("user-1")
        }
        let server = FakeTwoFactorServer(username: "mckayclemens", isOn: isOn)
        let model = TwoFactorModel(service: server, backup: BackupModel(service: backups, content: content), marks: freshMarks())
        await model.load()
        return Parts(model: model, server: server, recovery: recovery, backups: backups, content: content)
    }

    /// Up to the new authenticator's key.
    private func scan(_ parts: Parts) async throws -> TwoFactorSetup {
        await parts.model.turnOn()
        #expect(parts.model.step == .enterRecoveryKey)
        await parts.model.enterRecoveryKey(parts.recovery.encoded)
        guard case .scan(let setup) = parts.model.step else {
            Issue.record("No setup key on screen: \(parts.model.notice ?? "no notice")")
            throw AccountError.failed
        }
        return setup
    }

    @Test func turningItOnTakesTheRecoveryKeyAndACode() async throws {
        let parts = try await made()
        let model = parts.model
        #expect(model.phase == .off)
        #expect(model.showsPrompt)
        _ = try await scan(parts)
        #expect(await parts.server.twoFactorResetKey() == nil)
        #expect(await parts.server.confirmed.isEmpty)
        model.next()
        await model.confirm(FakeTwoFactorServer.goodCode)
        #expect(model.statusLabel == "On")
        #expect(model.step == .status)
        #expect(!model.showsPrompt)
        #expect(model.recoveryReady)
        #expect(await parts.server.confirmed.count == 1)
        #expect(try await parts.server.twoFactorResetKey() == TwoFactorResetKey(parts.recovery).publicKey)
    }

    @Test("The content key, its backup and who owns them stay as they were")
    func noEncryptionKeyChanges() async throws {
        let parts = try await made()
        let key = await parts.content.key, stored = await parts.backups.stored
        _ = try await scan(parts)
        parts.model.next()
        await parts.model.confirm(FakeTwoFactorServer.goodCode)
        #expect(await parts.content.key == key)
        #expect(await parts.content.adopted.isEmpty)
        #expect(await parts.backups.stored == stored)
    }

    @Test func withoutARecoveryKeyItMakesOneAndGoesOn() async throws {
        let parts = try await made(hasBackup: false)
        await parts.model.turnOn()
        guard case .scan = parts.model.step else { Issue.record("Not on the authenticator's key"); return }
        #expect(await parts.backups.stored != nil)
    }

    @Test func whenNoRecoveryKeyCanBeMadeItAsksForOneAndTurnsNothingOn() async throws {
        let parts = try await made(hasBackup: false)
        await parts.backups.fail(save: .offline)
        await parts.model.turnOn()
        #expect(parts.model.step == .makeRecoveryKey)
        #expect(await parts.server.made == 0)
    }

    @Test func theWrongRecoveryKeyMakesNothing() async throws {
        let parts = try await made()
        await parts.model.turnOn()
        await parts.model.enterRecoveryKey(try RecoveryKey.generate().encoded)
        #expect(parts.model.step == .enterRecoveryKey)
        #expect(parts.model.notice == AccountError.wrongRecoveryKey.message)
        #expect(await parts.server.made == 0)
    }

    @Test("If the connection drops before the recovery key is confirmed, it says so and a code finishes it")
    func anUnconfirmedRecoveryKeyIsFinishedLater() async throws {
        let parts = try await made()
        _ = try await scan(parts)
        parts.model.next()
        await parts.server.refuseKey(true)
        await parts.model.confirm(FakeTwoFactorServer.goodCode)
        #expect(parts.model.statusLabel == "On")
        #expect(!parts.model.recoveryReady)
        #expect(await parts.server.twoFactorResetKey() == nil)
        await parts.server.refuseKey(false)
        await parts.model.load()
        #expect(!parts.model.recoveryReady)
        await parts.model.confirmRecoveryKey()
        #expect(parts.model.step == .currentCode(.confirmRecoveryKey))
        await parts.model.enterCurrentCode("111111")
        #expect(!parts.model.recoveryReady)
        await parts.model.enterCurrentCode(FakeTwoFactorServer.goodCode)
        #expect(parts.model.recoveryReady)
        #expect(try await parts.server.twoFactorResetKey() == TwoFactorResetKey(parts.recovery).publicKey)
    }

    @Test func aServerWithoutTheWayBackInRefusesToTurnItOn() async throws {
        let parts = try await made()
        await parts.server.setReady(false)
        await parts.model.turnOn()
        #expect(parts.model.step == .status)
        #expect(parts.model.notice == AccountError.twoFactorUnavailable.message)
        #expect(await parts.server.made == 0)
    }

    @Test func alreadyOnFromAnotherDeviceMakesNothing() async throws {
        let parts = try await made(isOn: true)
        await parts.model.turnOn()
        #expect(parts.model.statusLabel == "On")
        #expect(parts.model.step == .status)
        #expect(await parts.server.made == 0)
    }

    @Test(arguments: [AccountError.codeExpired, .clockOff, .offline, .rateLimited])
    func aProblemSaysSoAndTurnsNothingOn(_ error: AccountError) async throws {
        let parts = try await made()
        let setup = try await scan(parts)
        parts.model.next()
        await parts.model.confirm("111111")
        #expect(parts.model.notice == AccountError.wrongCode.message)
        await parts.server.fail(error)
        await parts.model.confirm(FakeTwoFactorServer.goodCode)
        #expect(parts.model.notice == error.message)
        #expect(parts.model.step == .newCode(setup))
        #expect(parts.model.phase == .off)
        #expect(await parts.server.confirmed.isEmpty)
    }

    @Test func aScreenshotThrowsTheKeyAway() async throws {
        let parts = try await made()
        let old = try await scan(parts)
        await parts.model.setupKeyWasCaptured()
        guard case .scan(let new) = parts.model.step else { Issue.record("No new key"); return }
        #expect(new.id != old.id)
        #expect(await parts.server.unconfirmed == 1)
        await parts.server.fail(.offline)
        await parts.model.setupKeyWasCaptured()
        #expect(parts.model.step == .status)
    }

    @Test func setupFormRequiresSixDigitsAndTheCurrentSetup() async throws {
        let parts = try await made()
        let setup = try await scan(parts)
        #expect(parts.model.setupActionTitle == "Turn on")
        await parts.model.submitSetupCode("123", for: setup)
        #expect(parts.model.step == .scan(setup))
        await parts.model.submitSetupCode(FakeTwoFactorServer.goodCode, for: setup)
        #expect(parts.model.statusLabel == "On")
        #expect(parts.model.step == .status)
    }

    @Test func becomingAManagerDuringConfirmationKeepsTwoFactorOn() async throws {
        let parts = try await made(isOn: true)
        parts.model.ask(for: .turnOff)
        #expect(parts.model.step == .currentCode(.turnOff))
        parts.model.managedPublicGroup = { "Trail Crew" }
        await parts.model.enterCurrentCode(FakeTwoFactorServer.goodCode)
        #expect(parts.model.step == .status)
        #expect(await parts.server.confirmed == ["first"])
    }

    @Test func turningItOffNeedsACode() async throws {
        let parts = try await made(isOn: true)
        parts.model.ask(for: .turnOff)
        await parts.model.enterCurrentCode("49201")
        await parts.model.enterCurrentCode("111111")
        #expect(parts.model.notice == AccountError.wrongCode.message)
        #expect(await parts.server.confirmed == ["first"])
        await parts.model.enterCurrentCode(FakeTwoFactorServer.goodCode)
        #expect(parts.model.phase == .off)
        #expect(await parts.server.confirmed.isEmpty)
    }

    @Test func accountMoveShortcutRequiresRecoveryAndCurrentCode() async throws {
        let parts = try await made(isOn: true)
        await parts.model.openFromAccount(startsMove: true)
        #expect(parts.model.step == .enterRecoveryKey)
        await parts.model.enterRecoveryKey(parts.recovery.encoded)
        #expect(parts.model.step == .currentCode(.move))
        #expect(await parts.server.made == 0)
        let off = try await made(isOn: false)
        await off.model.openFromAccount(startsMove: true)
        #expect(off.model.step == .status)
        #expect(await off.server.made == 0)
    }

    @Test func movingNeedsACodeAndEndsTheOldAuthenticator() async throws {
        let parts = try await made(isOn: true)
        try await startMoving(parts)
        await parts.model.confirm(FakeTwoFactorServer.goodCode)
        #expect(await parts.server.confirmed == ["new-1"])
        #expect(parts.model.notice == nil)
        #expect(try await parts.server.twoFactorResetKey() == TwoFactorResetKey(parts.recovery).publicKey)
    }

    /// Up to the new app's first code.
    private func startMoving(_ parts: Parts) async throws {
        await parts.model.move()
        #expect(parts.model.step == .enterRecoveryKey)
        await parts.model.enterRecoveryKey(parts.recovery.encoded)
        #expect(parts.model.step == .currentCode(.move))
        await parts.model.enterCurrentCode("111111")
        #expect(await parts.server.made == 0)
        await parts.model.enterCurrentCode(FakeTwoFactorServer.goodCode)
        #expect(parts.model.setupActionTitle == "Move to this app")
        parts.model.next()
    }

    @Test func movingDoesNotStartWithoutTheRightRecoveryKey() async throws {
        let parts = try await made(isOn: true)
        await parts.model.move()
        await parts.model.enterRecoveryKey(try RecoveryKey.generate().encoded)
        #expect(parts.model.step == .enterRecoveryKey)
        await parts.model.enterRecoveryKey(parts.recovery.encoded)
        await parts.server.refuseKey(true)
        await parts.model.enterCurrentCode(FakeTwoFactorServer.goodCode)
        #expect(parts.model.step == .currentCode(.move))
        #expect(await parts.server.made == 0)
        #expect(await parts.server.confirmed == ["first"])
    }

    @Test("The old authenticator stays until the server has the recovery key for the new one")
    func anInterruptedMoveKeepsTheOldCodes() async throws {
        let parts = try await made(isOn: true)
        try await startMoving(parts)
        await parts.server.refuseKey(true)
        await parts.model.confirm(FakeTwoFactorServer.goodCode)
        #expect(await parts.server.confirmed == ["first", "new-1"])
        #expect(!parts.model.recoveryReady)
        #expect(parts.model.notice == AccountError.moveNotFinished.message)
        await parts.server.refuseKey(false)
        await parts.model.confirmRecoveryKey()
        await parts.model.enterCurrentCode(FakeTwoFactorServer.goodCode)
        #expect(await parts.server.confirmed == ["new-1"])
        #expect(parts.model.recoveryReady)
        #expect(try await parts.server.twoFactorResetKey() == TwoFactorResetKey(parts.recovery).publicKey)
    }

    @Test func managingAPublicGroupKeepsItOnAndKeepsAsking() async throws {
        let off = try await made()
        off.model.managedPublicGroup = { "Trail Crew" }
        off.model.hidePrompt()
        #expect(off.model.showsPrompt)
        #expect(off.model.statusLabel == "Required")
        let on = try await made(isOn: true)
        on.model.managedPublicGroup = { "Trail Crew" }
        on.model.ask(for: .turnOff)
        #expect(on.model.step == .status)
        await on.model.move()
        #expect(on.model.step == .enterRecoveryKey)
    }

    @Test func notNowHidesTheCard() async throws {
        let parts = try await made()
        parts.model.hidePrompt()
        #expect(!parts.model.showsPrompt)
    }

    @Test func offlineAssumesNothing() async throws {
        let parts = try await made(isOn: true)
        await parts.server.fail(.offline)
        await parts.model.tryAgain()
        #expect(parts.model.phase == .failed)
        #expect(parts.model.statusLabel == nil)
        #expect(!parts.model.showsPrompt)
    }

    @Test func theSetupKeyIsNeverPrinted() throws {
        let setup = TwoFactorSetup(id: "new-1", key: "JBSWY3DPEHPK3PXP", username: "mckayclemens")
        var dumped = ""
        dump(TwoFactorModel.Step.scan(setup), to: &dumped)
        for text in ["\(setup)", String(reflecting: setup), "\(TwoFactorModel.Step.scan(setup))", dumped] {
            #expect(!text.contains("JBSW"))
        }
        #expect(setup.groupedKey == "JBSW Y3DP EHPK 3PXP")
        #expect(setup.link?.absoluteString == "otpauth://totp/Totality:mckayclemens?secret=JBSWY3DPEHPK3PXP&issuer=Totality&algorithm=SHA1&digits=6&period=30")
    }

    @Test func onlySixDigitsAreACode() {
        #expect(TwoFactorModel.code("492 017") == "492017")
        #expect(TwoFactorModel.code("٤٩٢٠١٧") == "492017")
        #expect(TwoFactorModel.code("4920170") == nil)
        #expect(TwoFactorModel.code("49201a") == nil)
    }
}

@MainActor
@Suite("Signing in with two-factor on")
struct TwoFactorSignInTests {
    private func opened(_ server: FakeTwoFactorServer) async -> AccountModel {
        let model = AccountModel(service: server, marks: UserDefaults(suiteName: "test.\(UUID().uuidString)")!)
        await model.load()
        return model
    }

    @Test func thePasswordAloneSignsNobodyIn() async throws {
        let server = FakeTwoFactorServer(isOn: true)
        let model = await opened(server)
        await model.signIn(username: "mckayclemens", password: "correct horse battery")
        #expect(model.phase == .signedOut)
        #expect(!model.hasSignedInHere)
        #expect(model.signInStep == .code)
        #expect(model.notice == nil)
        #expect(await server.currentUsername() == nil)
        await model.enterCode("111111")
        #expect(model.notice == AccountError.wrongCode.message)
        #expect(model.phase == .signedOut)
        await model.enterCode(FakeTwoFactorServer.goodCode)
        #expect(model.phase == .signedIn(username: "mckayclemens"))
        #expect(model.signInStep == .password)
    }

    @Test func withItOffNothingChanges() async {
        let model = await opened(FakeTwoFactorServer())
        await model.signIn(username: "mckayclemens", password: "correct horse battery")
        #expect(model.phase == .signedIn(username: "mckayclemens"))
    }

    @Test func theRecoveryKeyGetsBackInAndTurnsItOff() async throws {
        let recovery = try RecoveryKey.generate()
        let server = FakeTwoFactorServer(isOn: true, resetKey: try TwoFactorResetKey(recovery).publicKey)
        let model = await opened(server)
        await model.signIn(username: "mckayclemens", password: "correct horse battery")
        model.useRecoveryKey()
        await model.signIn(recoveryKey: "not a recovery key")
        #expect(model.phase == .signedOut)
        await model.signIn(recoveryKey: try RecoveryKey.generate().encoded)
        #expect(model.notice == AccountError.wrongRecoveryKey.message)
        #expect(await server.confirmed == ["first"])
        await model.signIn(recoveryKey: recovery.encoded)
        #expect(model.phase == .signedIn(username: "mckayclemens"))
        #expect(await server.confirmed.isEmpty)
    }

    @Test func leftTooLongAsksForThePasswordAgain() async {
        let server = FakeTwoFactorServer(isOn: true)
        let model = await opened(server)
        await model.signIn(username: "mckayclemens", password: "correct horse battery")
        await server.dropWaiting()
        await model.enterCode(FakeTwoFactorServer.goodCode)
        #expect(model.signInStep == .password)
        #expect(model.notice == AccountError.signInEnded.message)
    }

    @Test func backDropsTheHalfSignIn() async {
        let server = FakeTwoFactorServer(isOn: true)
        let model = await opened(server)
        await model.signIn(username: "mckayclemens", password: "correct horse battery")
        model.useRecoveryKey()
        model.signInBack()
        #expect(model.signInStep == .code)
        model.signInBack()
        #expect(model.signInStep == .password)
        await model.enterCode(FakeTwoFactorServer.goodCode)
        #expect(model.phase == .signedOut)
    }

    @Test func aRecoveryKeyNobodyConfirmedIsRefused() async throws {
        let server = FakeTwoFactorServer(isOn: true)
        let model = await opened(server)
        await model.signIn(username: "mckayclemens", password: "correct horse battery")
        model.useRecoveryKey()
        await model.signIn(recoveryKey: try RecoveryKey.generate().encoded)
        #expect(model.phase == .signedOut)
        #expect(model.notice == AccountError.recoveryKeyNotOnFile.message)
    }

    @Test("Opening the app from nothing checks the saved sign-in too")
    func aColdLaunchChecksTheSession() async {
        let server = FakeTwoFactorServer(username: "mckayclemens")
        await server.endSession()
        let model = AccountModel(service: server, marks: UserDefaults(suiteName: "test.\(UUID().uuidString)")!)
        await model.checkSession()
        #expect(model.phase == .signedOut)
        #expect(model.notice == AccountError.signInEnded.message)
    }

    @Test("A device signed in before two-factor was turned on is asked to sign in, but not just for being offline")
    func aDeviceSignedInBefore() async {
        let server = FakeTwoFactorServer(username: "mckayclemens")
        let model = await opened(server)
        await model.checkSession()
        #expect(model.phase == .signedIn(username: "mckayclemens"))
        await server.endSession()
        await server.fail(.offline)
        await model.checkSession()
        #expect(model.phase == .signedIn(username: "mckayclemens"))
        await server.fail(nil)
        await model.checkSession()
        #expect(model.phase == .signedOut)
        #expect(model.notice == AccountError.signInEnded.message)
    }

    private func refusal(_ code: ErrorCode, date: Date = .now) -> AuthError {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return .api(
            message: "raw server text", errorCode: code, underlyingData: Data(),
            underlyingResponse: HTTPURLResponse(
                url: URL(string: "https://abc.supabase.co")!, statusCode: 422, httpVersion: nil,
                headerFields: ["Date": format.string(from: date)]
            )!
        )
    }

    @Test func theServersRefusalsAreSaidPlainly() {
        #expect(SupabaseAccountService.accountError(from: refusal(.mfaVerificationFailed)) == .wrongCode)
        #expect(SupabaseAccountService.accountError(from: refusal(.mfaVerificationFailed, date: .now - 300)) == .clockOff)
        #expect(SupabaseAccountService.accountError(from: refusal(.mfaChallengeExpired)) == .codeExpired)
        #expect(SupabaseAccountService.accountError(from: refusal(.mfaVerificationRejected)) == .rateLimited)
        #expect(SupabaseAccountService.accountError(from: refusal(.insufficientAAL)) == .signInEnded)
        #expect(SupabaseAccountService.accountError(from: refusal(.mfaTOTPEnrollDisabled)) == .twoFactorUnavailable)
        #expect(SupabaseAccountService.accountError(from: AuthError.sessionMissing) == .signInEnded)
    }

    @Test func onlyTheServerSayingSoEndsASession() {
        for over in [ErrorCode.sessionNotFound, .sessionExpired, .refreshTokenNotFound, .userNotFound] {
            #expect(SupabaseAccountService.saysSessionIsOver(refusal(over)))
        }
        #expect(SupabaseAccountService.saysSessionIsOver(AuthError.sessionMissing))
        for unsure in [ErrorCode.unexpectedFailure, .overRequestRateLimit, .unknown] {
            #expect(!SupabaseAccountService.saysSessionIsOver(refusal(unsure)))
        }
        #expect(!SupabaseAccountService.saysSessionIsOver(URLError(.notConnectedToInternet)))
        #expect(!SupabaseAccountService.saysSessionIsOver(URLError(.timedOut)))
    }

    @Test("A session the SDK already dropped is told apart from a Keychain that can't be read")
    func aDroppedSessionIsRemembered() throws {
        let storage = SessionStorage(store: MemoryKeyStore())
        #expect(!storage.wasRemoved)
        try storage.store(key: "session", value: Data("one".utf8))
        #expect(!storage.wasRemoved)
        try storage.remove(key: "session")
        #expect(storage.wasRemoved)
        try storage.store(key: "session", value: Data("two".utf8))
        #expect(!storage.wasRemoved)
    }

    @Test func aTokenSaysWhetherItGaveACode() {
        func token(_ claims: String) -> String { "e30.\(Data(claims.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")).x" }
        #expect(JWTClaims.level(token(#"{"aal":"aal2"}"#)) == "aal2")
        #expect(JWTClaims.level(token(#"{"aal":"aal1"}"#)) == "aal1")
        #expect(JWTClaims.level(token("{}")) == nil)
        #expect(JWTClaims.level("nonsense") == nil)
    }
}
