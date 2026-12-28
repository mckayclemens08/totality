import Foundation
import Testing
import TotalityCore
@testable import TotalityAccount

/// Account two-user device case (docs/two-user-test-plan.md §§1–2; server side in `backend-tests/account.test.js`).
/// §2 cases:
/// 1-2. Cross-key/account isolation: separate key stores yield distinct `DeviceKey.publicKey` and do not share keys; single-session store has no multi-record forged-swap table.
/// 3. Same-phone switch / sign-out: `AccountModel.signOut()` resets phase, profile, and device registration, and `SessionStorage.remove` clears the session store.
/// 4-5. Sharing/block/removal: live sign-out keychain clearing and account deletion wait for Layer C; server RLS/deletion is in `backend-tests/account.test.js`.
@Suite struct AccountAccountSwitchTwoUserTests {
    @MainActor @Test func singleDeviceSignOutRequiresTheSelectedAccountAndRetriesMessages() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = Stage3DeletionFakeService()
        let model = AccountModel(service: service, marks: defaults)
        let here = AccountDevice(id: UUID(), name: "iPhone", platform: "ios", isThisDevice: true, binding: UUID())
        let away = AccountDevice(id: UUID(), name: "iPhone", platform: "ios", isThisDevice: false,
                                 binding: UUID(), matrixDevice: "SECOND")
        await service.setDevices([here, away])
        await model.load()
        await model.loadDevices()
        #expect(here.displayName != away.displayName)
        #expect(await model.removeDevice(here) == false)
        var targets: [String] = []
        model.revokeMatrixDevice = { name, device in
            targets.append("\(name)/\(device)")
            return targets.count == 2
        }
        #expect(await model.removeDevice(away) == false)
        #expect(model.registeredDevices == [here, away])
        #expect(model.notice?.contains("Messages") == true)
        #expect(await model.removeDevice(away))
        #expect(targets == ["throwaway_user/SECOND", "throwaway_user/SECOND"])
        #expect(model.registeredDevices == [here])
        await model.signOut()
        await service.setDevices([])
        await model.signIn(username: "marigold", password: "Pine-Maple-Trail-72")
        #expect(await model.removeDevice(away) == false)
        #expect(await service.revocations == [away.id, away.id, away.id])
    }

    @MainActor @Test func secondAccountCannotInheritTheFirst() async throws {
        let suite = "acct-2u-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let service = FakeAccountService(username: "marigold")
        let model = AccountModel(service: service, marks: defaults)
        await model.load()
        _ = await model.saveProfile(displayName: "Marigold", bio: "Private bio")
        #expect(model.phase == .signedIn(username: "marigold"))
        #expect(model.profile?.displayName == "Marigold")

        await model.signOut()
        #expect(model.phase == .signedOut)
        #expect(model.profile == nil)
        #expect(!model.deviceRegistered)
        #expect(await service.currentUsername() == nil)

        let keys = MemoryKeyStore()
        let session = SessionStorage(store: keys)
        try session.store(key: "session", value: Data(UUID().uuidString.utf8))
        #expect(try session.retrieve(key: "session") != nil)
        try session.remove(key: "session")
        #expect(try SessionStorage(store: keys).retrieve(key: "session") == nil)
        #expect(keys.names.isEmpty)
    }

    @Test func accountsHaveDistinctDeviceKeysAndIsolatedSecrets() throws {
        let storeA = MemoryKeyStore()
        let storeB = MemoryKeyStore()
        let pubA = try DeviceKey.publicKey(in: storeA)
        let pubB = try DeviceKey.publicKey(in: storeB)
        #expect(pubA != pubB)

        let name = "totality.test.session-secret"
        try storeA.save(Data("marigold-token".utf8), as: name)
        #expect(try storeB.load(name) == nil)
        try storeA.delete(name)
        #expect(try storeA.load(name) == nil)
    }
}
