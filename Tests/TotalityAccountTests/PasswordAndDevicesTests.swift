import Foundation
import Testing
import TotalityCore
@testable import TotalityAccount

private actor FakeAccountSecurityService: AccountService {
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

    func changePassword(currentPassword: String, newPassword: String, signOutOthers: Bool) async throws {
        if failCurrent { throw AccountError.wrongPassword }
        calls.append("change:\(signOutOthers)")
    }

    func signOutOtherDevices() async throws {
        calls.append("signOutOthers")
    }
}

@MainActor
@Suite("Password change (A9) and per-device sign-out (B9)")
struct PasswordAndDevicesTests {
    @Test func passwordValidationAndDefaultSignOutOthers() async {
        let service = FakeAccountSecurityService()
        let model = AccountModel(service: service)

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
        #expect(await model.signOutOtherDevices())
        #expect(await service.calls == ["signOutOthers"])
        #expect(AccountError.passwordChangedSignOutFailed.message.contains("password was updated"))
    }
}
