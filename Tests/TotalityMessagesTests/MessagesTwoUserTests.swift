import Foundation
import Testing
import TotalityCore
@testable import TotalityMessages

/// Messages two-user device case (docs/two-user-test-plan.md §§1–2; server requests in `backend-tests/message-requests.test.js`).
/// §2 cases:
/// 1-2. Cross-key & forged swap: `ComposerStore` under a distinct key refuses to read A's draft (`read("draft") == nil`), and E2EE room/Once isolation lives in `MessagesOnceTwoUserTests` (`OnceTests.swift:482`) & `MessagesPushWordsTests.swift`.
/// 3. Same-phone switch: `MessagesSecrets` + `MessagesStorePaths` separate store keys and paths per account, `MessagesModel.disconnect()` clears `chats`, `requests`, and wipes `ComposerStore`, and `ChatModel.close()` runs teardown once.
/// 4-5. Request gate & block: covered on server (`backend-tests/message-requests.test.js`, `two-user.test.js`).
@Suite struct MessagesAccountSwitchTwoUserTests {
    @MainActor @Test func secondAccountCannotInheritTheFirst() async throws {
        let keys = KeysInMemory()
        let first = UUID().uuidString.lowercased()
        let second = UUID().uuidString.lowercased()
        let a = MessagesSecrets(keys: keys, account: first)
        let b = MessagesSecrets(keys: keys, account: second)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = try MessagesStorePaths(account: first, support: dir, caches: dir)
        let other = try MessagesStorePaths(account: second, support: dir, caches: dir)
        #expect(paths.data != other.data)
        let original = try a.storeKey(for: paths)
        #expect(try keys.load(b.storeKeyName) == nil)
        #expect(try b.storeKey(for: other) != original)
        #expect(try keys.load(a.storeKeyName) == original)
        #expect(a.sessionName != b.sessionName)
        #expect(a.storeKeyName != b.storeKeyName)
    }

    @MainActor @Test func disconnectClearsChatAndRequestPreviews() async throws {
        let account = UUID().uuidString.lowercased()
        let service = FakeService(account: account, user: "mira", chats: [
            ChatSummary(id: "!camp", title: "Trip planning", lastMessage: "Meet at noon"),
            ChatSummary(id: "!invite", title: "Trail club", isRequest: true, from: "@lee:usetotality.com"),
        ])
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let composer = ComposerStore(directory: dir, storeKey: Data(repeating: 7, count: 32))
        service.composerStore = composer
        let room = composer.scoped(room: "!camp", thread: nil)
        let draft = Data("Bring water".utf8)
        try room.write(draft, as: "draft")
        #expect(try room.read("draft") == draft)
        let other = ComposerStore(directory: dir, storeKey: Data(repeating: 8, count: 32))
        #expect((try? other.scoped(room: "!camp", thread: nil).read("draft")) == nil)
        let model = MessagesModel(account: { account }, connector: { _ in service })
        await model.connect()
        for _ in 0..<100 where model.chats.isEmpty || model.requests.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(model.chats.count == 1 && model.requests.count == 1)
        await model.disconnect()
        #expect(model.chats.isEmpty && model.requests.isEmpty)
        #expect(throws: MessagesError.notSignedIn) { try room.read("draft") }
        #expect(!FileManager.default.fileExists(atPath: dir.path))
        #expect(model.phase == .idle && service.stopped)
    }

    @MainActor @Test func closingChatRunsTeardownOnceBeforeAccountSwitch() throws {
        let channel = FakeChannel()
        let suite = "msg-2u-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let chat = ChatModel(channel: channel, ownUserID: "@alice:usetotality.com", defaults: defaults)
        var teardowns = 0
        chat.onClosing = { teardowns += 1 }
        chat.close()
        chat.close()
        #expect(teardowns == 1)
    }
}
