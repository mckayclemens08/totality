import Foundation
import Testing
import TotalityCore
@testable import TotalityAccount

/// Account two-user device case (docs/two-user-test-plan.md §§1–2; server side in backend-tests/account.test.js).
/// §2 cases:
/// 1-2. Cross-key/account isolation: separate key stores yield distinct device keys and isolate secrets (`DeviceKey.publicKey`).
/// 3. Same-phone switch / sign-out: `SessionStorage.remove` clears the stored session across readers and leaves zero keys behind.
/// 4-5. Sharing/block/removal: handled on server (`backend-tests/account.test.js`, `two-user.test.js`).
@Suite struct AccountAccountSwitchTwoUserTests {
    @MainActor @Test func secondAccountCannotInheritTheFirst() async throws {
        let keys = MemoryKeyStore()
        let session = SessionStorage(store: keys)
        try session.store(key: "session", value: Data(UUID().uuidString.utf8))
        #expect(try session.retrieve(key: "session") != nil)
        try session.remove(key: "session")
        #expect(try SessionStorage(store: keys).retrieve(key: "session") == nil)
        #expect(keys.names.isEmpty)
    }

    @Test func signingOutWipesKeyStoreAndAccountsHaveDistinctDeviceKeys() throws {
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
