import Foundation
import Testing
import TotalityCore
@testable import TotalityAccount

actor Stage3DeletionFakeService: AccountService {
    var username: String? = "throwaway_user"
    var scheduled: AccountDeletionStatus?
    var requestedUsernames: [String] = []
    var cancelCount = 0
    var devices: [AccountDevice] = []
    var revocations: [UUID] = []
    func switchUser(to name: String) { username = name; scheduled = nil }
    func setDevices(_ rows: [AccountDevice]) { devices = rows }
    func listDevices() async throws -> [AccountDevice] { devices }
    func revokeDevice(id: UUID, binding: UUID, finish: Bool) async throws {
        guard devices.contains(where: { $0.id == id && $0.binding == binding }) else { throw AccountError.failed }
        revocations.append(id)
        if finish { devices.removeAll { $0.id == id } }
    }

    func currentUsername() async -> String? { username }
    func signUp(username: Username, password: String) async throws { self.username = username.value }
    func signIn(username: Username, password: String) async throws { self.username = username.value }
    func registerDevice() async throws {}
    func signOut() async throws -> SignOutResult { username = nil; return .complete }
    func loadProfile() async throws -> Profile { Profile(username: username ?? "throwaway_user") }
    func saveProfile(displayName: String?, bio: String?, links: [String]) async throws {}
    func updatePhoto(_ jpeg: Data?) async throws -> URL? { nil }
    func webPageIsPublished() async throws -> Bool { false }
    func setWebPage(published: Bool) async throws {}
    func lookUpProfile(_ username: Username) async throws -> PublicProfile? { nil }
    func setUpMessagesAccount() async throws -> String { username ?? "throwaway_user" }
    func changePassword(currentPassword: String, newPassword: String, signOutOthers: Bool) async throws {}
    func signOutOtherDevices() async throws {}

    func requestAccountDeletion(username: Username) async throws -> AccountDeletionStatus {
        requestedUsernames.append(username.value)
        let status = AccountDeletionStatus(scheduledFor: Date().addingTimeInterval(7 * 86_400))
        scheduled = status
        return status
    }

    func cancelAccountDeletion() async throws {
        cancelCount += 1
        scheduled = nil
    }

    private var checkFails = false
    func failChecks(_ fail: Bool) { checkFails = fail }
    func fetchAccountDeletionStatus() async throws -> AccountDeletionStatus? {
        if checkFails { throw AccountError.failed }
        return scheduled
    }
}

@Suite("Stage 3 Account & Setup")
struct Stage3AccountTests {
    @MainActor @Test func deletionScheduleStaysWithItsAccount() async throws {
        let suite = "delete-owner-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = Stage3DeletionFakeService()
        let model = AccountModel(service: service, marks: defaults)
        await model.restore()
        model.ownedGroups = { [] }
        let scheduled = await model.requestAccountDeletion(typedUsername: "throwaway_user")
        #expect(scheduled)
        await service.switchUser(to: "second_hiker")
        await model.load()
        #expect(model.phase == .signedIn(username: "second_hiker"))
        #expect(model.deletionStatus == nil)
        let cancelled = await model.cancelAccountDeletion()
        #expect(!cancelled)
        #expect(await service.cancelCount == 0)
    }

    @MainActor @Test func deletionStatusRetryAndCancellation() async throws {
        let suite = "delete-retry-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = Stage3DeletionFakeService()
        let model = AccountModel(service: service, marks: defaults)
        await model.restore()
        await service.failChecks(true)
        await model.loadDeletionStatus()
        #expect(model.deletionCheck == .failed)
        #expect(model.deletionStatus == nil)

        model.ownedGroups = { [] }
        let duplicate = await model.requestAccountDeletion(typedUsername: "throwaway_user")
        #expect(!duplicate)
        #expect(await service.requestedUsernames.isEmpty)

        let name = try #require(Username("throwaway_user"))
        let schedule = try await service.requestAccountDeletion(username: name)
        await service.failChecks(false)
        await model.loadDeletionStatus()
        #expect(model.deletionCheck == .verified)
        #expect(model.deletionStatus == schedule)

        await service.failChecks(true)
        await model.loadDeletionStatus()
        #expect(model.deletionCheck == .failed)
        #expect(model.deletionStatus == schedule)
        let cancelled = await model.cancelAccountDeletion()
        #expect(cancelled)
        #expect(model.deletionCheck == .verified)
        #expect(model.deletionStatus == nil)
        #expect(await service.cancelCount == 1)
    }

    #if DEBUG
    @MainActor @Test func isolatedDeletionCapture() async {
        let preview = DebugPreviewAccount.deletionModel()
        await preview.restore()
        await preview.loadDeletionStatus()
        #expect(preview.deletionStatus?.canCancel(at: Date()) == true)
        await preview.cancelAccountDeletion()
        await preview.loadDeletionStatus()
        #expect(preview.deletionStatus == nil)
        #expect(preview.ownedGroups?()?.isEmpty == true)
    }

    @MainActor @Test func browserCaptureChecksSlotBeforeApproval() async {
        let browser = await DebugPreviewAccount.checkedBrowser()
        guard case .confirming(let label, let code) = browser.phase else {
            Issue.record("Expected a checked browser slot")
            return
        }
        #expect(label == "Safari on a Mac")
        #expect(code.filter { $0.isNumber }.count == 6)
        browser.decline()
        await browser.approve()
        #expect(browser.phase == .scanning)
        let approved = await DebugPreviewAccount.checkedBrowser()
        await approved.approve()
        #expect(approved.phase == .done)
    }

    @MainActor @Test func signInCaptureStopsAtCodeAndOffersRecovery() async {
        let preview = await DebugPreviewAccount.codeSignIn()
        #expect(preview.signInStep == .code)
        await preview.enterCode("123 456")
        #expect(preview.notice == AccountError.wrongCode.message)
        preview.useRecoveryKey()
        #expect(preview.signInStep == .recoveryKey)
        preview.signInBack()
        #expect(preview.signInStep == .code)
        preview.signInBack()
        #expect(preview.signInStep == .password)
    }

    @MainActor @Test func authenticatorCapturesUseDisposableBackup() async throws {
        let setup = try await DebugPreviewAccount.twoFactor(route: "tf-setup")
        guard case .scan(let original) = setup.step else {
            Issue.record("Expected authenticator setup")
            return
        }
        await setup.setupKeyWasCaptured()
        await setup.submitSetupCode("123456", for: original)
        guard case .scan(let replacement) = setup.step else {
            Issue.record("A stale code advanced the replacement setup")
            return
        }
        #expect(original.id != replacement.id)
        await setup.submitSetupCode("123456", for: replacement)
        #expect(setup.notice == AccountError.wrongCode.message)
        #expect(setup.phase == .off)
        let retry = try await DebugPreviewAccount.twoFactor(route: "tf-code")
        guard case .newCode = retry.step else { Issue.record("Expected code entry"); return }
        #expect(retry.notice == AccountError.wrongCode.message)
        let off = try await DebugPreviewAccount.twoFactor(route: "tf-off")
        #expect(off.step == .currentCode(.turnOff))
        #expect(off.back())
        #expect(off.step == .status)
        #expect(off.statusLabel == "On")
    }

    @MainActor @Test func weakPasswordCaptureUsesSignupValidation() async {
        let preview = DebugPreviewAccount.makeModel()
        await DebugPreviewAccount.submitWeakPassword(to: preview)
        #expect(preview.problemField == .password)
        #expect(preview.notice == CommonPasswords.message)
        #expect(!preview.showWelcomeAfterSignUp)
    }
    #endif

    @Test("CommonPasswords rejects guessed passwords locally")
    func commonPasswordsBlocked() {
        #expect(CommonPasswords.isCommon("password1234"))
        #expect(CommonPasswords.isCommon("PASSWORD1234"))
        #expect(CommonPasswords.isCommon("qwerty123456"))
        #expect(CommonPasswords.isCommon("123456789012"))
        #expect(CommonPasswords.isCommon("aaaaaaaaaaaa"))
        #expect(CommonPasswords.isCommon("totality2026"))
        #expect(!CommonPasswords.isCommon("Cedar!Ridge#7421"))
        #expect(!CommonPasswords.isCommon("Kestrel-Map-Orbit-9"))
    }

    @MainActor
    @Test("Sign up refuses common password and shows You're in on success")
    func signUpCommonPasswordAndWelcome() async throws {
        let suite = "stage3-acct-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let service = FakeAccountService()
        let model = AccountModel(service: service, marks: defaults)

        await model.signUp(username: "new_hiker", password: "password1234")
        #expect(model.notice == CommonPasswords.message)
        #expect(model.problemField == .password)
        #expect(model.phase != .signedIn(username: "new_hiker"))

        await model.signUp(username: "new_hiker", password: "Cedar!Ridge#7421")
        #expect(model.phase == .signedIn(username: "new_hiker"))
        #expect(model.showWelcomeAfterSignUp)
        #expect(model.showsSetupWelcome)
        model.finishWelcome()
        #expect(!model.showsSetupWelcome)
        #expect(!model.showsSignInPage)
        #expect(await service.signUps == ["new_hiker"])

        await model.signOut()
        #expect(!model.showWelcomeAfterSignUp)
    }

    @MainActor
    @Test("Delete account blocks on owned groups and wrong username, then schedules and cancels")
    func accountDeletionFlowOnThrowawayAccount() async throws {
        let suite = "stage3-del-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let service = Stage3DeletionFakeService()
        let model = AccountModel(service: service, marks: defaults)
        await model.load()

        model.ownedGroups = { nil }
        let unverified = await model.requestAccountDeletion(typedUsername: "throwaway_user")
        #expect(!unverified)
        #expect(await service.requestedUsernames.isEmpty)

        model.ownedGroups = { [OwnedGroupBlocker(id: "!room:usetotality.com", name: "Trail Crew")] }
        let blocked = await model.requestAccountDeletion(typedUsername: "throwaway_user")
        #expect(!blocked)
        #expect(model.deletionStatus == nil)
        #expect(await service.requestedUsernames.isEmpty)

        model.ownedGroups = { [] }
        let wrongName = await model.requestAccountDeletion(typedUsername: "someone_else")
        #expect(!wrongName)
        #expect(model.deletionStatus == nil)

        let scheduled = await model.requestAccountDeletion(typedUsername: "@Throwaway_User")
        #expect(scheduled)
        #expect(model.deletionStatus != nil)
        #expect(await service.requestedUsernames == ["throwaway_user"])

        let cancelled = await model.cancelAccountDeletion()
        #expect(cancelled)
        #expect(model.deletionStatus == nil)
        #expect(await service.cancelCount == 1)
    }

    @MainActor
    @Test("Sync headline and unified storage line stay concise and consistent")
    func syncHeadlineAndStorageSum() async throws {
        let suite = "stage3-storage-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sync = SyncModel(defaults: defaults)
        #expect(AccountPage.syncHeadline(sync, failedCount: 0) == "Sync off")

        let storage = StorageModel(sources: .init(
            account: { "u1" },
            sealed: { StorageQuota(used: 1_000_000_000, limit: 2_000_000_000) },
            mailbox: { StorageQuota(used: 200_000_000, limit: 1_000_000_000) },
            parts: { _ in [StoragePart(name: "Reader", bytes: 500_000_000)] }
        ), defaults: defaults)
        #expect(AccountPage.unifiedStorageLine(storage) == nil)
        sync.storage = storage
        sync.run = { _ in
            var report = SyncReport()
            report.byteCount = 950_000_000
            report.rejected = 1
            return report
        }
        await sync.syncNow()
        await storage.refresh()
        let expected = StorageQuota(used: 1_200_000_000, limit: 3_000_000_000)
        #expect(storage.combinedQuota == expected)
        #expect(AccountPage.unifiedStorageLine(storage) == expected.line)
        #expect(!sync.isNearlyFull)
        #expect(sync.unresolvedCount == 1)
        #expect(AccountPage.syncHeadline(sync, failedCount: sync.unresolvedCount) == "1 thing didn’t sync")
    }

    @Test("Cancellation closes at the deadline and cannot resume a partially purged account")
    func deletionDeadline() {
        let deadline = Date(timeIntervalSince1970: 1_800_000_000)
        let status = AccountDeletionStatus(scheduledFor: deadline)
        #expect(status.canCancel(at: deadline.addingTimeInterval(-1)))
        #expect(!status.canCancel(at: deadline))
        let started = AccountDeletionStatus(scheduledFor: deadline, completedSteps: [.sealedFiles])
        #expect(!started.canCancel(at: deadline.addingTimeInterval(-1)))
    }

    @Test("Only a server-confirmed date starts the deletion countdown")
    func deletionConfirmation() throws {
        let response = Data(#"{"scheduledFor":"2027-01-03T12:00:00.123456+00:00","completedSteps":[],"pendingSteps":["sealed_files"]}"#.utf8)
        let status = try SupabaseAccountService.decodeDeletionStatus(response)
        #expect(status.pendingSteps == [.sealedFiles])
        #expect(throws: (any Error).self) {
            try SupabaseAccountService.decodeDeletionStatus(Data("{}".utf8))
        }
    }

    @Test("AccountDeletionStatus username matching trims @ and ignores case")
    func usernameMatching() {
        #expect(AccountDeletionStatus.usernameMatches("  @McKay  ", expected: "mckay"))
        #expect(!AccountDeletionStatus.usernameMatches("", expected: "mckay"))
        #expect(!AccountDeletionStatus.usernameMatches("@@mckay", expected: "mckay"))
        #expect(!AccountDeletionStatus.usernameMatches("mckay@", expected: "mckay"))
        #expect(!AccountDeletionStatus.usernameMatches("other", expected: "mckay"))
    }

    @Test("readableModelName maps hardware identifiers cleanly without exposing raw personal names")
    func readableDeviceModelNames() {
        #expect(SupabaseAccountService.readableModelName("iPhone16,1") == "iPhone 15 Pro")
        #expect(SupabaseAccountService.readableModelName("iPhone17,2") == "iPhone 16 Pro Max")
        #expect(SupabaseAccountService.readableModelName("iPhone14,5") == "iPhone 13")
        #if canImport(UIKit)
        #expect(SupabaseAccountService.readableModelName("arm64").contains("Simulator"))
        #else
        #expect(SupabaseAccountService.readableModelName("arm64") == "Mac")
        #endif
    }

    @MainActor
    @Test("ACC-10 sync headline never says synced before first sync and translates raw Postgrest errors")
    func syncHeadlineAndFriendlyErrors() throws {
        let suite = "stage3-sync-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let sync = SyncModel(defaults: defaults)
        #expect(AccountPage.syncHeadline(sync, failedCount: 0) == "Sync off")

        let raw = "PostgrestError(code: \"22P02\", message: \"invalid input value for enum content_kind_t\")"
        let friendly = AccountPage.friendlySyncError(raw)
        #expect(!friendly.contains("PostgrestError"))
        #expect(!friendly.contains("content_kind"))
        #expect(friendly.contains("safe on this iPhone"))

        let offline = AccountPage.friendlySyncError("The request timed out while offline.")
        #expect(offline.contains("online"))
    }
}
