import Foundation
import Testing
import TotalityCore
@testable import TotalityAccount

private actor FakeAccountSecurityService: AccountService, BrowsersService {
    let browser = WebBrowser(id: UUID(), label: "Safari", lastSeen: .now, matrixDevice: "WEB")
    var paired = false
    var unavailable = false
    var removed = false
    var failDevice = false
    func pair(failDevice: Bool = false) { paired = true; self.failDevice = failDevice }
    func failListing() { unavailable = true }
    func browsers() async throws -> [WebBrowser] {
        if unavailable { throw AccountError.offline }
        return paired ? [browser] : []
    }
    func removeBrowser(_ id: UUID) async throws -> String? {
        guard id == browser.id else { throw AccountError.failed }
        removed = true
        return browser.matrixDevice
    }
    func deleteWebMatrixDevice(_ device: String) async throws {
        if failDevice { throw AccountError.failed }
    }
    var calls: [String] = []
    var failCurrent = false

    func currentUsername() async -> String? { "mckay" }
    func signUp(username: Username, password: String) async throws {}
    func signIn(username: Username, password: String) async throws {}
    func registerDevice() async throws {}
    func signOut() async throws -> SignOutResult { .complete }
    func loadProfile() async throws -> Profile { throw AccountError.failed }
    func saveProfile(displayName: String?, bio: String?, links: [String]) async throws {}
    func updatePhoto(_ jpeg: Data?) async throws -> URL? { nil }
    func webPageIsPublished() async throws -> Bool { false }
    func setWebPage(published: Bool) async throws {}
    func lookUpProfile(_ username: Username) async throws -> PublicProfile? { nil }
    func setUpMessagesAccount() async throws -> String { "mckay" }

    func enrollReset(owner: String, key: String, password: String, code: String) async throws -> Bool {
        guard owner == "user-1", key.count == 64, !password.isEmpty else { throw AccountError.failed }
        calls.append("enroll")
        guard !code.isEmpty else { throw AccountError.codeNeeded }
        return code.count == 6
    }

    func changePassword(currentPassword: String, newPassword: String, signOutOthers: Bool) async throws {
        if failCurrent { throw AccountError.wrongPassword }
        if signOutOthers { paired = false }
        calls.append("change:\(signOutOthers)")
    }

    func signOutOtherDevices() async throws {
        paired = false
        calls.append("signOutOthers")
    }
}

@MainActor
@Suite("Password change (A9) and per-device sign-out (B9)")
struct PasswordAndDevicesTests {
    @Test func forgotPasswordRequiresProofBeforeTheRowDisappears() async throws {
        let service = FakeAccountSecurityService()
        let remote = FakeBackupService()
        await remote.requireProof()
        let backup = BackupModel(service: remote, content: FakeContentKeys(key: try ContentRootKey.generate()),
                                 saved: SavedRecoveryKeys(store: MemoryKeychain()))
        let model = AccountModel(service: service, backup: backup)
        await model.restore()
        await backup.load()
        let password = UUID().uuidString
        #expect(await model.turnOnForgotPassword(password: "", code: "") == false)
        #expect(await service.calls.isEmpty)
        #expect(await model.turnOnForgotPassword(password: password, code: "") == false)
        #expect(model.needsResetCode && backup.offersResetEnrollment)
        #expect(await model.turnOnForgotPassword(password: password, code: "12") == false)
        #expect(await model.turnOnForgotPassword(password: password, code: "123456"))
        #expect(!backup.offersResetEnrollment)
        #expect(await service.calls == ["enroll", "enroll"])
    }

    @Test func currentPhoneLeadsWithoutReorderingOtherDevices() {
        let phones = [false, true, false].map {
            AccountDevice(id: UUID(), name: "iPhone", platform: "ios", isThisDevice: $0)
        }
        #expect(AccountModel.currentDeviceFirst(phones) == [phones[1], phones[0], phones[2]])
        #expect(AccountModel.currentDeviceFirst([]).isEmpty)
    }

    @Test func passwordValidationAndDefaultSignOutOthers() async {
        let service = FakeAccountSecurityService()
        let model = AccountModel(service: service)
        model.browsers = BrowsersModel(service: service)
        await model.load()
        model.revokeOtherMatrixSessions = { _ in true }

        // Rejects empty current, short new, and mismatched confirmation before calling backend.
        #expect(await model.changePassword(current: "", new: "longenough1", confirmation: "longenough1") == false)
        #expect(await model.changePassword(current: "oldpassword1", new: "short", confirmation: "short") == false)
        #expect(await model.changePassword(current: "oldpassword1", new: "longenough1", confirmation: "different12") == false)
        #expect(await service.calls.isEmpty)

        // Default signOutOthers is true.
        #expect(await model.changePassword(current: "oldpassword12", new: "longenough12", confirmation: "longenough12"))
        #expect(await model.changePassword(current: "longenough12", new: "anotherpass12", confirmation: "anotherpass12", signOutOthers: false))
        #expect(await service.calls == ["change:true", "change:false"])
    }

    @Test func signOutOtherDevicesCallsService() async {
        let service = FakeAccountSecurityService()
        let model = AccountModel(service: service)
        model.browsers = BrowsersModel(service: service)
        await model.load()
        model.revokeOtherMatrixSessions = { _ in true }
        #expect(await model.signOutOtherDevices())
        #expect(await service.calls == ["signOutOthers"])
        #expect(AccountError.passwordChangedSignOutFailed.message.contains("password was updated"))
    }

    @Test func appLimitsMatrixDeletionToOtherDevicesOfTheSignedInAccount() throws {
        // The SDK bridge is compiled only in the iPhone target.
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let app = root.appendingPathComponent("App/Totality")
        let view = try String(contentsOf: app.appendingPathComponent("RootView.swift"), encoding: .utf8)
        let bridge = try String(contentsOf: app.appendingPathComponent("MatrixMessagesService.swift"), encoding: .utf8)
        #expect(view.contains("id == SignedInAccount.shared.id"))
        #expect(view.contains("try await MatrixMessagesService.revokeOtherSessions("))
        #expect(bridge.contains("guard connected.account == account"))
        #expect(bridge.contains("guard ids.contains(session.deviceId)"))
        #expect(bridge.contains("let others = ids.filter { $0 != session.deviceId }"))
        #expect(bridge.contains(#"["devices": others, "auth": auth]"#))
        #expect(!bridge.contains("/logout/all"))
    }

    @Test func snapshotsBrowsersBeforeRevocationAndReportsPartialResults() async {
        let service = FakeAccountSecurityService()
        let model = AccountModel(service: service)
        model.browsers = BrowsersModel(service: service)
        await model.load()
        var attempts = 0
        model.revokeOtherMatrixSessions = { _ in attempts += 1; return true }
        await service.pair(failDevice: true)
        #expect(await model.signOutOtherDevices() == false)
        #expect(await service.removed)
        #expect(model.notice != nil)
        await service.failListing()
        #expect(await model.signOutOtherDevices() == false)
        #expect(attempts == 2)
    }

    @Test func passwordChangedButMatrixSignOutFailed() async {
        let service = FakeAccountSecurityService()
        let model = AccountModel(service: service)
        model.browsers = BrowsersModel(service: service)
        await model.load()
        await service.pair()
        model.revokeOtherMatrixSessions = { _ in false }
        #expect(await model.changePassword(current: "oldpassword12", new: "longenough12", confirmation: "longenough12") == false)
        #expect(await service.removed)
        #expect(model.notice == AccountError.passwordChangedSignOutFailed.message)
    }
}
